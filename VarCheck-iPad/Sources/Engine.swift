import CoreVideo
import Foundation
import Metal
import VarCheckCore

/// Phần chạy liên tục, không phụ thuộc giao diện: 3 camera → PROGRAM 60 khung/giây → live.
/// Giao diện hay màn VAR có bận cũng không chạm tới luồng này.
final class Engine {
    struct Stats {
        var programFps = 0
        var delayMs = 300
        var droppedTicks = 0
        var error: String?
    }

    /// Số ô camera tối đa (mỗi ô trống gần như không tốn gì).
    static let cameraCount = 12  // 17/12: "thêm bao nhiêu camera cũng được"
    let mixer = AudioMixer()
    /// Ô hình phụ: chiếu 1 camera vào hộp điều khiển iPhone / kẻ vạch sân.
    private let extra = Locked<(camera: Int, sink: FrameSink)?>(nil)
    let discovery = Discovery()
    let cameras: [Camera]
    /// Nơi hiện hình lên màn (không có khi chạy tự kiểm tra).
    private let screens = Locked<(program: FrameSink, tiles: [FrameSink])?>(nil)

    private let q = DispatchQueue(label: "program", qos: .userInteractive)
    private let active = Locked(0)
    private let live = Locked<LiveSession?>(nil)
    private let output = Locked(OutputSpec())
    private let overlay = Locked<Renderer.Overlay?>(nil)
    private let shared = Locked(Stats())
    private let renderer = Renderer()
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var poolSpec = OutputSpec()
    private var delay = DelayControl()
    private var t0: Int64 = 0
    private var n: Int64 = 0
    private let drawn = Locked(0)
    private let inGpu = Locked(0)
    private var activity: NSObjectProtocol?

    init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VarCheck/ghi-vong")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = discovery
        cameras = (0..<Engine.cameraCount).map { Camera(index: $0, discovery: d, dir: dir) }
        for c in cameras {
            c.onAudio.value = { [weak c, mixer] d, t in
                guard let c, let a = c.audioFormat.value else { return }
                mixer.add(c.index, d, a, at: t + c.syncUs.value)
            }
        }
        if renderer == nil { shared.with { $0.error = "Máy này không dùng được Metal" } }
    }

    func attach(program: FrameSink, tiles: [FrameSink]) { screens.value = (program, tiles) }

    func start() {
        // Không cho macOS ngủ hay bóp app khi cửa sổ bị che
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled, .latencyCritical], reason: "Đang quay và live")
        discovery.start()
        q.async {
            self.t0 = nowUs()
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: self.q)
            t.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .microseconds(200))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    var stats: Stats { shared.value }
    var liveStats: LiveSession.Stats? { live.value?.stats }
    var isLive: Bool { live.value != nil }

    func cut(to i: Int) {
        active.value = i
        mixer.set(active: i)
    }
    func preview(_ camera: Int?, _ sink: FrameSink?) {
        extra.value = camera.flatMap { c in sink.map { (c, $0) } }
    }

    /// Bảng điểm (hoặc giờ) trên hình. [refWidth] = bề rộng khung mà ảnh được vẽ cho; [at] = vị trí 0…1 trong phần còn trống.
    func setOverlay(_ g: (image: CGImage, size: CGSize)?, refWidth: CGFloat = 1920, at p: CGPoint = .zero) {
        guard let g, let r = renderer, let t = r.texture(g.image) else {
            overlay.value = nil
            return
        }
        let w = g.size.width / refWidth
        let h = g.size.height / (refWidth * 9 / 16)
        overlay.value = Renderer.Overlay(texture: t, rect: CGRect(x: p.x * (1 - w), y: p.y * (1 - h), width: w, height: h))
    }

    // MARK: - Live

    func goLive(_ target: RTMPTarget, _ spec: OutputSpec) -> Bool {
        guard live.value == nil, let s = LiveSession(target: target, output: spec) else { return false }
        output.value = spec
        mixer.start { [weak s] d, t in s?.audio(d, t) }
        live.value = s
        Log.write("live", "bắt đầu \(spec.width)x\(spec.height) \(spec.fps) khung/giây \(spec.bitrate / 1000) kbps")
        return true
    }
    /// Độ nét PROGRAM (chỉ đổi khi không live).
    func setOutput(_ spec: OutputSpec) { if live.value == nil { output.value = spec } }

    func stopLive() {
        let s = live.with { l -> LiveSession? in
            defer { l = nil }
            return l
        }
        mixer.stop()
        s?.stop()
    }

    // MARK: - VAR

    /// Mở màn VAR từ dữ liệu đã ghi. Chỉ đọc, không chạm tới live hay việc ghi.
    @MainActor
    func openReplay(_ cams: [Int], windowUs: Int64, views: [VideoView]) -> Replay? {
        openReplay(cams, from: freeze(windowUs: windowUs), views: views)
    }

    struct Frozen {
        let frames: [RecFrame]
        let syncUs: Int64
        var fps: Int {
            guard let a = frames.first, let b = frames.last, b.wallUs > a.wallUs else { return 0 }
            return Int((Double(frames.count - 1) * 1_000_000 / Double(b.wallUs - a.wallUs)).rounded())
        }
    }

    /// Chốt đoạn ghi của mọi camera lúc bấm VAR: đổi góc xem trong VAR vẫn là cùng một đoạn.
    func freeze(windowUs: Int64) -> [Int: Frozen] {
        var r = [Int: Frozen]()
        for c in cameras {
            let f = c.recorder.snapshot(windowUs: windowUs)
            if f.first?.key == true { r[c.index] = Frozen(frames: f, syncUs: c.syncUs.value) }
        }
        return r
    }

    @MainActor
    func openReplay(_ cams: [Int], from frozen: [Int: Frozen], views: [VideoView]) -> Replay? {
        var tracks = [ReplayTrack]()
        for (v, i) in zip(views, cams) {
            if let f = frozen[i], let t = ReplayTrack(index: i, frames: f.frames, syncUs: f.syncUs, view: v) { tracks.append(t) }
        }
        Log.write("VAR", "mở góc \(tracks.map { $0.index + 1 }), \(tracks.map { $0.count }) khung")
        return Replay(tracks)
    }

    // MARK: - Nhịp 60 khung/giây

    private func tick() {
        let now = nowUs()
        let k = Int64((Double(now - t0) * 60 / 1_000_000).rounded())
        guard k > n else { return }
        if k > n + 1 { shared.with { $0.droppedTicks += Int(k - n - 1) } }
        n = k
        let target = t0 + k * 1_000_000 / 60 - delay.delayUs

        var current: CVPixelBuffer?
        let a = active.value
        let tiles = screens.value?.tiles // 3 ô camera bên dưới cũng 60 khung/giây như PROGRAM
        let ex = extra.value
        for c in cameras {
            let pb = c.pick(target)
            if c.index == a { current = pb }
            tiles?[c.index].show(pb)
            if let e = ex, e.camera == c.index { e.sink.show(pb) }
        }
        compose(current, target, k)

        if k % 60 == 0 { second(k / 60) }
    }

    private func compose(_ pb: CVPixelBuffer?, _ target: Int64, _ k: Int64) {
        let o = output.value
        // GPU kẹt thì bỏ nhịp này, không dồn việc
        guard let r = renderer, inGpu.value < 3, let dst = buffer(o), let cvt = r.target(dst),
              let tex = CVMetalTextureGetTexture(cvt), let cmd = r.queue.makeCommandBuffer() else {
            shared.with { $0.droppedTicks += 1 }
            return
        }
        r.draw(pb, to: tex, overlays: overlay.value.map { [$0] } ?? [], cmd)
        let session = live.value
        let toLive = o.fps >= 60 || k % 2 == 0
        inGpu.with { $0 += 1 }
        cmd.addCompletedHandler { [weak self] _ in
            withExtendedLifetime(cvt) {}
            guard let self else { return }
            self.inGpu.with { $0 -= 1 }
            self.drawn.with { $0 += 1 }
            if toLive { session?.video(dst, target) }
            self.screens.value?.program.show(dst)
        }
        cmd.commit()
    }

    private func buffer(_ o: OutputSpec) -> CVPixelBuffer? {
        if pool == nil || poolSpec.width != o.width || poolSpec.height != o.height {
            poolSpec = o
            let a: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: o.width, kCVPixelBufferHeightKey: o.height,
                kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, a as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        if let pb {
            CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        return pb
    }

    private func second(_ s: Int64) {
        let d = drawn.with { v -> Int in
            defer { v = 0 }
            return v
        }
        let ms = Int(delay.delayUs / 1000)
        shared.with { $0.programFps = d; $0.delayMs = ms }
        // Camera nhanh chờ camera chậm; đổi dưới 8 ms thì để yên cho khỏi rung
        var lat = [Int: Int64]()
        for c in cameras { if let l = c.latencyUs { lat[c.index] = l } }
        let off = CamSync.offsets(lat)
        for c in cameras {
            let v = off[c.index] ?? 0
            if abs(v - c.syncUs.value) >= 8_000 { c.syncUs.value = v }
        }
        if s % 5 == 0 { delay.step(late: cameras.reduce(0) { $0 + $1.takeLate() }) }
        if s % 10 == 0 {
            let cams = cameras.filter { $0.isSet }.map { c -> String in
                let t = c.stats
                return "\(c.index + 1):\(t.live ? "\(t.fps)kh \(String(format: "%.1f", t.mbps))Mb trễ \(t.latencyMs.map { "\($0)" } ?? "?") nối lại \(t.reconnects)" : t.state)"
            }
            Log.write("máy", "PROGRAM \(d) khung/giây, trễ \(ms) ms, bỏ nhịp \(shared.value.droppedTicks) | " + cams.joined(separator: " | "))
        }
    }
}
