import Combine
import CoreVideo
import Foundation

/// 1 góc trong màn VAR: giải mã cả nhóm khung quanh chỗ đang xem rồi giữ trong bộ nhớ,
/// nên lùi / tiến từng khung và kéo qua lại đều hiện ngay.
final class ReplayTrack {
    let index: Int
    let view: VideoView
    private let sink: FrameSink
    private let frames: [RecFrame]
    /// Các nhóm khung, mỗi nhóm bắt đầu bằng khung khoá.
    private let groups: [Range<Int>]
    private let groupOf: [Int]
    /// Giờ chung = giờ khung + [syncUs] (đồng bộ tự động + chỉnh tay).
    private let autoSyncUs: Int64
    var manualUs: Int64 = 0

    private struct State {
        var pictures = [Int: CVPixelBuffer]()
        var complete = Set<Int>()
        var want = 0
        var running = false
        var closed = false
        var failed = false
    }
    private let state = Locked(State())
    private let q: DispatchQueue
    private var shown = -1
    private static let maxFrames = 260

    var failed: Bool { state.with { $0.failed } }

    init?(index: Int, frames: [RecFrame], syncUs: Int64, view: VideoView) {
        guard let first = frames.first, first.key else { return nil }
        self.index = index
        self.frames = frames
        self.view = view
        sink = view.sink
        autoSyncUs = syncUs
        let keys = frames.indices.filter { frames[$0].key }
        var g = [Range<Int>]()
        var of = [Int](repeating: 0, count: frames.count)
        for (n, k) in keys.enumerated() {
            let e = n + 1 < keys.count ? keys[n + 1] : frames.count
            g.append(k..<e)
            for i in k..<e { of[i] = n }
        }
        groups = g
        groupOf = of
        q = DispatchQueue(label: "var\(index + 1)", qos: .userInteractive)
    }

    private var syncUs: Int64 { autoSyncUs + manualUs }
    var startUs: Int64 { frames[0].wallUs + syncUs }
    var endUs: Int64 { frames[frames.count - 1].wallUs + syncUs }
    var count: Int { frames.count }
    func time(_ i: Int) -> Int64 { frames[min(max(0, i), frames.count - 1)].wallUs + syncUs }

    /// Khung gần mốc [t] nhất.
    func frame(at t: Int64) -> Int {
        let w = t - syncUs
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let m = (lo + hi) / 2
            if frames[m].wallUs < w { lo = m + 1 } else { hi = m }
        }
        if lo > 0, w - frames[lo - 1].wallUs < frames[lo].wallUs - w { lo -= 1 }
        return lo
    }

    func has(_ i: Int) -> Bool { state.with { $0.failed || $0.pictures[i] != nil } }

    /// Muốn xem khung [i]: có sẵn thì hiện luôn, chưa có thì giải mã (và hiện khi xong).
    func show(_ i: Int) {
        let (pb, start) = state.with { s -> (CVPixelBuffer?, Bool) in
            s.want = i
            let go = !s.running && !s.closed
            if go { s.running = true }
            return (s.pictures[i], go)
        }
        if let pb { if shown != i { shown = i; sink.show(pb) } } else { shown = -1 }
        if start { q.async { self.work() } }
    }

    private func next() -> Int? {
        state.with { s -> Int? in
            if s.closed { s.running = false; return nil }
            let g = groupOf[s.want]
            for c in [g, g + 1, g - 1] where groups.indices.contains(c) && !s.complete.contains(c) { return c }
            s.running = false
            return nil
        }
    }

    private func work() {
        while let g = next() { autoreleasepool { decode(g) } }
    }

    private func decode(_ g: Int) {
        var got = 0
        var index = 0
        let d = H264Decoder(sync: true) { [weak self] pb, _ in
            guard let self else { return }
            got += 1
            let hit = self.state.with { s -> Bool in
                s.pictures[index] = pb
                // Khung khoá đầu nhóm hiện tạm ngay: kéo nhanh qua nhiều chỗ vẫn thấy hình chạy theo tay
                return !s.closed && s.want == index || (!s.closed && index == self.groups[g].lowerBound && self.groupOf[s.want] == g)
            }
            if hit { self.sink.show(pb) }
        }
        for i in groups[g] {
            let stop = state.with { s -> Bool in
                // Đang giải mã trước mà người xem đã nhảy sang chỗ chưa có → bỏ, làm chỗ đó trước
                let w = groupOf[s.want]
                guard s.closed || (i > groups[g].lowerBound && w != g && !s.complete.contains(w)) else { return false }
                for k in groups[g] { s.pictures[k] = nil }
                return true
            }
            if stop { d.close(); return }
            index = i
            guard let b = frames[i].read() else { continue }
            d.decode(b, format: frames[i].format, key: frames[i].key, timeUs: frames[i].wallUs)
        }
        d.close()
        state.with { s in
            s.complete.insert(g)
            if got == 0 { s.failed = true } else { s.failed = false }
            // Khung hỏng: lấy khung liền trước để màn không đứng chờ mãi
            var last: CVPixelBuffer?
            for i in groups[g] {
                if let p = s.pictures[i] { last = p } else if let l = last { s.pictures[i] = l }
            }
            let first = groups[g].compactMap { s.pictures[$0] }.first
            for i in groups[g] where s.pictures[i] == nil { s.pictures[i] = first }
            let w = groupOf[s.want]
            while s.pictures.count > Self.maxFrames, s.complete.count > 3,
                  let far = s.complete.max(by: { abs($0 - w) < abs($1 - w) }) {
                s.complete.remove(far)
                for i in groups[far] { s.pictures[i] = nil }
            }
        }
    }

    func close() {
        state.with { $0.closed = true; $0.pictures = [:]; $0.complete = [] }
    }
}

/// Màn VAR: 1–2 góc trên cùng một trục thời gian. Mọi hàm gọi trên main.
@MainActor
final class Replay: ObservableObject {
    let tracks: [ReplayTrack]
    let startUs: Int64
    let endUs: Int64
    @Published private(set) var cursor: Int64
    @Published private(set) var playing = false
    @Published var speed = 1.0
    @Published private(set) var offsetMs = 0
    private var timer: Timer?
    private var lastTick: Int64 = 0
    private var position: Double // vị trí thật khi chạy chậm

    init?(_ t: [ReplayTrack]) {
        guard let m = t.first else { return nil }
        tracks = t
        startUs = m.startUs
        endUs = m.endUs
        cursor = m.endUs
        position = Double(m.endUs)
        for x in t { x.view.zoomable = true; x.view.resetZoom(); x.view.sink.show(nil) }
        // Mở ở 6 giây trước lúc bấm (như bản tablet): pha bóng vừa xong thường nằm ở đây
        seek(m.endUs - 6_000_000)
    }

    private var master: ReplayTrack { tracks[0] }
    /// Khoảng cách 1 khung của góc chính (µs).
    var frameUs: Int64 { max(5_000, (endUs - startUs) / Int64(max(1, master.count - 1))) }

    func seek(_ t: Int64) {
        let c = min(endUs, max(startUs, t))
        cursor = master.time(master.frame(at: c)) // luôn đứng đúng 1 khung thật của góc chính
        position = Double(cursor)
        refresh()
    }

    private func refresh() { for t in tracks { t.show(t.frame(at: cursor)) } }

    func step(_ n: Int) {
        pause()
        seek(master.time(master.frame(at: cursor) + n))
    }
    func skip(_ us: Int64) { seek(cursor + us) }
    /// Tua [n] khung thật của góc chính (âm = lùi), không dừng phát.
    func skipFrames(_ n: Int) { seek(master.time(master.frame(at: cursor) + n)) }

    func toggle() { playing ? pause() : play() }
    func play() {
        if cursor >= endUs - 20_000 { seek(startUs) }
        playing = true
        lastTick = nowUs()
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func pause() {
        guard playing else { return }
        playing = false
        timer?.invalidate()
        timer = nil
        seek(cursor)
    }

    private func tick() {
        let now = nowUs()
        let dt = Double(min(100_000, now - lastTick))
        lastTick = now
        // Góc nào chưa giải mã kịp thì mọi góc cùng chờ, không chạy lệch nhau
        let next = position + dt * speed
        let c = min(endUs, Int64(next))
        let ready = tracks.allSatisfy { $0.has($0.frame(at: c)) }
        if ready {
            position = next
            cursor = c
        } else {
            for t in tracks { t.show(t.frame(at: c)) }
            return
        }
        refresh()
        if cursor >= endUs { pause() }
    }

    /// Chỉnh tay độ lệch của góc thứ hai.
    func nudge(_ ms: Int) {
        guard tracks.count > 1 else { return }
        setOffset(offsetMs + ms)
    }
    func setOffset(_ ms: Int) {
        guard tracks.count > 1 else { return }
        offsetMs = min(3000, max(-3000, ms))
        tracks[1].manualUs = Int64(offsetMs) * 1000
        refresh()
    }

    func close() {
        timer?.invalidate()
        timer = nil
        playing = false
        tracks.forEach { $0.close() }
    }
}
