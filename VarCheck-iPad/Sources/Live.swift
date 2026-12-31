import CoreVideo
import Foundation
import Network
import Security
import VarCheckCore

enum Destination: String, Codable, CaseIterable, Identifiable {
    case facebook, youtube, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .facebook: return "Facebook (giải)"
        case .youtube: return "YouTube (tập)"
        case .custom: return "Máy chủ khác"
        }
    }
    /// Chữ trên nút LIVE: ghi rõ chế độ để khỏi phát nhầm nơi.
    var button: String {
        switch self {
        case .facebook: return "LIVE THI ĐẤU\nFacebook"
        case .youtube: return "LIVE TẬP LUYỆN\nYouTube"
        case .custom: return "PHÁT LIVE\nRTMP"
        }
    }
    var short: String {
        switch self {
        case .facebook: return "Facebook"
        case .youtube: return "YouTube"
        case .custom: return "RTMP"
        }
    }
    var server: String {
        switch self {
        case .facebook: return "rtmps://live-api-s.facebook.com:443/rtmp/"
        case .youtube: return "rtmps://a.rtmps.youtube.com/live2"
        case .custom: return ""
        }
    }
}

/// Khoá live chỉ nằm trong Keychain của máy Mac.
enum KeyStore {
    private static func query(_ d: Destination) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.varcheck.pad.stream", kSecAttrAccount: d.rawValue]
    }
    static func load(_ d: Destination) -> String {
        var q = query(d)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    @discardableResult
    static func save(_ d: Destination, _ key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty {
            let r = SecItemDelete(query(d) as CFDictionary)
            return r == errSecSuccess || r == errSecItemNotFound
        }
        let data = [kSecValueData: Data(k.utf8)] as CFDictionary
        let r = SecItemUpdate(query(d) as CFDictionary, data)
        guard r == errSecItemNotFound else { return r == errSecSuccess }
        var q = query(d)
        q[kSecValueData] = Data(k.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// 1 buổi live: nén hình, xếp hàng, gửi RTMP, tự nối lại khi mạng hỏng.
final class LiveSession {
    struct Stats {
        var state = "Đang nối…"
        var onAir = false
        var sentFps = 0
        var mbps = 0.0
        var reconnects = 0
        var drops = 0
        var skipped = 0
        var seconds = 0
        var longestGapMs = 0
    }

    private let target: RTMPTarget
    private let output: OutputSpec
    private let audioRate: Int
    private let audioConfig: [UInt8]
    private let q = DispatchQueue(label: "live", qos: .userInteractive)
    private var encoder: H264Encoder?
    private let shared = Locked(Stats())
    private let gate: Locked<AudioGate>

    // Chỉ dùng trên [q]
    private var conn: NWConnection?
    private var rtmp: RTMPPublisher?
    private var gen = 0
    private var publishing = false
    private var stopped = false
    private var queue = SendQueue(maxMs: 3_000)
    private var params: (sps: [UInt8], pps: [UInt8])?
    private var base: Int64?
    private var inflight = 0
    private var lastSent: Int64 = 0
    private var lastVideoSent: Int64 = 0
    private var startedAt: Int64 = 0
    private var fails = 0
    private var sentFrames = 0
    private var sentBytes = 0
    private var ticks = 0
    private var timer: DispatchSourceTimer?

    private static let stallUs: Int64 = 8_000_000

    /// Tiếng luôn là AAC 48 kHz 1 kênh từ [AudioMixer]; chỗ không có tiếng thì chèn im lặng.
    init?(target: RTMPTarget, output: OutputSpec) {
        self.target = target
        self.output = output
        audioRate = 48_000
        audioConfig = aacConfig(rate: 48_000)
        let silence = silentAAC(rate: audioRate)
        if silence.isEmpty { Log.write("live", "không tạo được tiếng im lặng") }
        gate = Locked(AudioGate(rate: audioRate, silence: silence))
        encoder = H264Encoder(output) { [weak self] f in self?.encoded(f) }
        guard encoder != nil else { return nil }
        q.async {
            self.startedAt = nowUs()
            self.connect()
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    var stats: Stats { shared.value }

    func stop() {
        q.async {
            self.stopped = true
            self.timer?.cancel()
            self.timer = nil
            self.close()
            self.encoder = nil
            self.shared.with { $0.state = "Đã dừng"; $0.onAir = false }
            Log.write("live", "dừng")
        }
    }

    /// Tiếng đã trộn (luồng của bộ trộn tiếng).
    func audio(_ d: [UInt8], _ t: Int64) { gate.with { $0.push(d, at: t) } }

    /// 1 khung PROGRAM ở mốc giờ chung [timeUs] (luồng của bộ trộn).
    func video(_ pb: CVPixelBuffer, _ timeUs: Int64) {
        q.async {
            guard let e = self.encoder, !self.stopped else { return }
            if !e.encode(pb, timeUs: timeUs) { self.shared.with { $0.skipped += 1 } }
            let au = self.gate.with { $0.pull(timeUs) }
            guard self.publishing, let r = self.rtmp, let b = self.base else { return }
            for a in au where a.t >= b {
                let ts = UInt32(truncatingIfNeeded: (a.t - b) / 1000)
                self.push(.init(bytes: r.audio(a.d, ts: ts), tsMs: ts, video: false, key: false))
            }
        }
    }

    private func encoded(_ f: H264Encoder.Frame) {
        q.async {
            if let s = f.sps, let p = f.pps, s.count > 4 { self.params = (s, p) }
            guard self.publishing, let r = self.rtmp, let par = self.params else { return }
            if self.base == nil {
                guard f.key else { return }
                self.base = f.timeUs
                self.write(r.meta(width: self.output.width, height: self.output.height, fps: self.output.fps,
                                  bitrate: self.output.bitrate, audioRate: self.audioRate))
                self.write(r.videoHeader(sps: par.sps, pps: par.pps))
                self.write(r.audioHeader(self.audioConfig))
            }
            let ts = UInt32(truncatingIfNeeded: max(0, f.timeUs - self.base!) / 1000)
            self.push(.init(bytes: r.video(f.avcc, key: f.key, ts: ts), tsMs: ts, video: true, key: f.key))
        }
    }

    private func push(_ i: SendQueue.Item) {
        if queue.push(i) {
            Log.write("live", "mạng chậm → bỏ đoạn tồn, phát tiếp từ khung khoá mới")
            shared.with { $0.drops += 1 }
            encoder?.forceKey()
        }
        pump()
    }

    /// Chỉ đưa cho mạng một ít một, phần còn lại nằm trong hàng đợi của mình để còn bỏ được khi nghẽn.
    private func pump() {
        while inflight < 400_000, let i = queue.pop() {
            write(i.bytes)
            if i.video { sentFrames += 1 }
        }
    }

    private func write(_ b: [UInt8]) {
        guard let c = conn else { return }
        let n = b.count
        let g = gen
        if inflight == 0 { lastSent = nowUs() }
        inflight += n
        c.send(content: Data(b), completion: .contentProcessed { [weak self] err in
            guard let self, self.gen == g else { return }
            self.inflight -= n
            if err != nil { self.fail("Mất mạng"); return }
            let now = nowUs()
            if self.base != nil {
                if self.lastVideoSent > 0 {
                    let gap = Int((now - self.lastVideoSent) / 1000)
                    self.shared.with { $0.longestGapMs = max($0.longestGapMs, gap) }
                }
                self.lastVideoSent = now
            }
            self.lastSent = now
            self.sentBytes += n
            self.pump()
        })
    }

    // MARK: - Kết nối

    private func connect() {
        guard !stopped, conn == nil else { return }
        gen += 1
        let g = gen
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        let params = NWParameters(tls: target.tls ? NWProtocolTLS.Options() : nil, tcp: tcp)
        let c = NWConnection(host: NWEndpoint.Host(target.host), port: NWEndpoint.Port(rawValue: target.port) ?? 1935, using: params)
        let r = RTMPPublisher(target)
        conn = c
        rtmp = r
        inflight = 0
        lastSent = nowUs()
        Log.write("live", "nối tới \(target)")
        c.stateUpdateHandler = { [weak self] st in
            guard let self, self.gen == g else { return }
            switch st {
            case .ready:
                self.write(r.start())
                self.read(c, g)
            case .failed(let e), .waiting(let e):
                self.fail("Không nối được máy chủ (\(e.localizedDescription))")
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.gen == g, !self.publishing, !self.stopped else { return }
            self.fail("Máy chủ không trả lời")
        }
    }

    private func read(_ c: NWConnection, _ g: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, self.gen == g else { return }
            if let data, !data.isEmpty, let r = self.rtmp {
                do {
                    for a in try r.receive([UInt8](data)) {
                        guard self.gen == g else { return }
                        switch a {
                        case .send(let b): self.write(b)
                        case .publishing:
                            Log.write("live", "đã lên sóng")
                            self.publishing = true
                            self.base = nil
                            self.queue.reset()
                            self.fails = 0
                            self.encoder?.forceKey()
                            self.shared.with { $0.state = "ĐANG LIVE"; $0.onAir = true }
                        case .failed(let why): self.fail(why)
                        }
                    }
                } catch {
                    self.fail("\(error)")
                }
            }
            guard self.gen == g else { return }
            if done || error != nil { self.fail("Máy chủ ngắt kết nối") } else { self.read(c, g) }
        }
    }

    private func close() {
        gen += 1
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        rtmp = nil
        publishing = false
        base = nil
        queue.reset()
        inflight = 0
        lastVideoSent = 0
    }

    private func fail(_ why: String) {
        guard !stopped else { return }
        let was = publishing
        close()
        fails += 1
        let wait = was ? 0.2 : min(5, Double(fails))
        Log.write("live", "\(why) → nối lại sau \(wait) s")
        shared.with {
            $0.state = why + " – đang nối lại…"
            $0.onAir = false
            $0.reconnects += 1
        }
        let g = gen
        q.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.gen == g else { return }
            self.connect()
        }
    }

    private func tick() {
        let (f, b) = (sentFrames, sentBytes)
        sentFrames = 0
        sentBytes = 0
        let now = nowUs()
        shared.with {
            $0.sentFps = f
            $0.mbps = Double(b) * 8 / 1_000_000
            $0.seconds = Int((now - startedAt) / 1_000_000)
        }
        ticks += 1
        if ticks % 10 == 0 {
            let s = shared.value
            Log.write("live", "\(s.onAir ? "LIVE" : "chưa nối") \(f) khung/giây \(String(format: "%.1f", s.mbps)) Mbps, chờ gửi \(queue.count), "
                + "nối lại \(s.reconnects), bỏ đoạn \(s.drops), bỏ khung \(s.skipped), trống dài nhất \(s.longestGapMs) ms")
        }
        // Đã đưa dữ liệu mà 8 giây không đi được byte nào → đường truyền chết dù chưa báo lỗi
        if publishing, inflight > 0, now - lastSent > Self.stallUs { fail("8 giây không gửi được hình") }
    }
}
