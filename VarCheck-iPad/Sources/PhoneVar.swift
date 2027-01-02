import AVFoundation
import CoreMedia
import Foundation
import VarCheckCore

/// VAR iPhone (như Tab 3.97+): VAR Cam 1.14+ tự lưu từng đoạn 2 giây trong iPhone. Khi CHECK VAR, iPad tải các đoạn đó
/// (mới nhất trước) và thay vào hình iPad tự ghi → xem đúng hình gốc iPhone, không mất khung vì Wi-Fi.
final class PhoneVarJob {
    /// Đoạn 2 s trên iPhone theo giờ iPad: 0 chưa tải · 1 đang tải · 2 đã tải · 3 đã ghép vào hình VAR.
    struct PSeg: Equatable {
        let startUs: Int64
        let endUs: Int64
        var state: Int
    }
    struct Remote {
        let name: String
        let startMs: Int64
        let endMs: Int64
    }

    let index: Int
    private let host: String
    private let pin: String
    private let offUs: Int64
    private let fromUs: Int64
    private let toUs: Int64
    private let dir: URL
    private let cancelled = Locked(false)
    /// Gọi trên main.
    var onStrip: (([PSeg]) -> Void)?
    var onFrames: (([RecFrame]) -> Void)?
    var onWhy: ((String) -> Void)?
    /// Camera vạch (VAR Cam 1.15+): vạch đã căn và các lần bóng nảy iPhone dò được, giờ đã đổi sang giờ iPad.
    var onLine: ((PadLine?) -> Void)?
    var onBounces: (([PadBounce]) -> Void)?

    /// [clockOffUs] = giờ iPad − giờ iPhone, [latencyUs] = độ trễ hình; cùng cách đổi giờ như bản Tab / Windows.
    init(index: Int, host: String, pin: String, clockOffUs: Int64, latencyUs: Int64, fromUs: Int64, toUs: Int64) {
        self.index = index
        self.host = host
        self.pin = pin
        offUs = clockOffUs + latencyUs
        self.fromUs = fromUs
        self.toUs = toUs
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("var-iphone-\(index)-\(UUID().uuidString.prefix(6))")
    }

    func start() { Thread { self.run() }.start() }
    func cancel() { cancelled.value = true }

    private func main(_ f: @escaping () -> Void) { DispatchQueue.main.async { if !self.cancelled.value { f() } } }

    private func run() {
        guard let res = varList() else {
            main { self.onWhy?("iPhone chưa có VAR trong máy (cần VAR Cam 1.14 trở lên)") }
            Log.write("VAR iPhone", "cam\(index + 1): iPhone không trả danh sách VAR")
            return
        }
        let (list, extra) = res
        func s(_ r: Remote) -> Int64 { r.startMs * 1000 + offUs }
        func e(_ r: Remote) -> Int64 { r.endMs * 1000 + offUs }
        let line = PadLine(extra["line"])
        let bounces = ((extra["bounces"] as? [[String: Any]]) ?? []).compactMap { PadBounce($0, offUs: offUs) }
            .filter { $0.us >= fromUs - 1_000_000 && $0.us <= toUs + 2_000_000 }
        main { self.onLine?(line); self.onBounces?(bounces) }
        if !bounces.isEmpty { Log.write("VAR iPhone", "cam\(index + 1): \(bounces.count) lần bóng nảy gần vạch") }
        let order = list.filter { e($0) > fromUs && s($0) < toUs + 2_000_000 }.sorted { $0.startMs < $1.startMs }
        guard !order.isEmpty else {
            main { self.onWhy?("iPhone chưa ghi đoạn nào trong khoảng này") }
            return
        }
        var strip = order.map { PSeg(startUs: s($0), endUs: e($0), state: 0) }
        func publish() { let c = strip; main { self.onStrip?(c) } }
        publish()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let file = RecFile(dir: dir) else { return }
        var frames = [RecFrame]()
        var pending = [Int]()
        var got = 0
        let t0 = Date()
        // Mới nhất trước (thường là chỗ vừa có tình huống)
        for i in order.indices.reversed() {
            if cancelled.value { break }
            strip[i].state = 1
            publish()
            let r = order[i]
            let url = dir.appendingPathComponent(r.name)
            guard download(r.name, to: url) else {
                strip[i].state = 0
                publish()
                Log.write("VAR iPhone", "cam\(index + 1): không tải được \(r.name) → dừng, phần cũ hơn dùng hình iPad ghi")
                break
            }
            let f = Self.readMP4(url, startUs: s(r), into: file)
            try? FileManager.default.removeItem(at: url)
            guard !f.isEmpty else { strip[i].state = 0; publish(); continue }
            frames += f
            got += 1
            strip[i].state = 2
            pending.append(i)
            if got == 1 || pending.count >= 5 || i == order.indices.first {
                frames.sort { $0.wallUs < $1.wallUs }
                let all = frames
                for k in pending { strip[k].state = 3 }
                pending.removeAll()
                let c = strip
                main { self.onFrames?(all); self.onStrip?(c) }
            } else {
                publish()
            }
        }
        if !pending.isEmpty, !cancelled.value {
            frames.sort { $0.wallUs < $1.wallUs }
            for k in pending { strip[k].state = 3 }
            let all = frames, c = strip
            main { self.onFrames?(all); self.onStrip?(c) }
        }
        Log.write("VAR iPhone", "cam\(index + 1): tải \(got)/\(order.count) đoạn trong \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    }

    private func varList() -> ([Remote], [String: Any])? {
        let sem = DispatchSemaphore(value: 0)
        var out: ([Remote], [String: Any])?
        VarCamHTTP.call(host, "GET", "/var/list?flush=1", [:], pin: pin, timeout: 3) { code, j in
            if code == 200, j["pts"] as? String == "host", let a = j["segments"] as? [[String: Any]] {
                let segs: [Remote] = a.compactMap { o in
                    guard let n = o["name"] as? String, let s = (o["startMs"] as? NSNumber)?.int64Value,
                          let e = (o["endMs"] as? NSNumber)?.int64Value else { return nil }
                    return Remote(name: n, startMs: s, endMs: e)
                }
                out = (segs, j)
            }
            sem.signal()
        }
        sem.wait()
        return out
    }

    private func download(_ name: String, to url: URL) -> Bool {
        guard let u = URL(string: "http://\(host):8555/var/seg/\(name)") else { return false }
        var req = URLRequest(url: u, timeoutInterval: 8)
        if !pin.isEmpty { req.setValue(pin, forHTTPHeaderField: "X-VarCam-Pin") }
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.downloadTask(with: req) { tmp, resp, _ in
            if let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 {
                try? FileManager.default.removeItem(at: url)
                ok = (try? FileManager.default.moveItem(at: tmp, to: url)) != nil
            }
            sem.signal()
        }.resume()
        sem.wait()
        return ok
    }

    /// Đọc khung H.264/H.265 nguyên gốc trong file MP4 (không giải mã), ghi vào [file], trả về các khung theo giờ iPad.
    static func readMP4(_ url: URL, startUs: Int64, into file: RecFile) -> [RecFrame] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { return [] }
        var frames = [RecFrame]()
        var format: VideoFormat?
        var lenSize = 4
        var firstPts: Int64?
        while let sb = out.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            if format == nil, let fd = CMSampleBufferGetFormatDescription(sb) {
                (format, lenSize) = videoFormat(fd)
            }
            guard let f = format else { continue }
            let len = CMBlockBufferGetDataLength(bb)
            var raw = [UInt8](repeating: 0, count: len)
            guard CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: &raw) == noErr else { continue }
            let data = lenSize == 4 ? raw : relength(raw, lenSize)
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            let us = Int64(CMTimeGetSeconds(pts) * 1_000_000)
            let p0 = firstPts ?? us
            firstPts = p0
            var key = true
            if let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [NSDictionary],
               let a = att.first, (a[kCMSampleAttachmentKey_NotSync] as? Bool) == true { key = false }
            guard let off = file.append(data) else { break }
            frames.append(RecFrame(file: file, offset: off, size: data.count, wallUs: startUs + us - p0, key: key, format: f))
        }
        // Khung theo thứ tự hiện (iPhone không dùng B-frame nên thường đã đúng)
        frames.sort { $0.wallUs < $1.wallUs }
        return frames
    }

    private static func videoFormat(_ fd: CMFormatDescription) -> (VideoFormat?, Int) {
        var n = 0, nal: Int32 = 4
        if CMFormatDescriptionGetMediaSubType(fd) == kCMVideoCodecType_HEVC {
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                                    parameterSetCountOut: &n, nalUnitHeaderLengthOut: &nal) == noErr, n >= 3 else { return (nil, 4) }
            let ps = (0..<n).compactMap { hevcSet(fd, $0) }
            func pick(_ t: UInt8) -> [UInt8] { ps.first { !$0.isEmpty && ($0[0] >> 1) & 0x3F == t } ?? [] }
            return (VideoFormat(vps: pick(32), sps: pick(33), pps: pick(34)), Int(nal))
        }
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                                parameterSetCountOut: &n, nalUnitHeaderLengthOut: &nal) == noErr, n >= 2,
              let sps = h264Set(fd, 0), let pps = h264Set(fd, 1) else { return (nil, 4) }
        return (VideoFormat(sps: sps, pps: pps), Int(nal))
    }

    private static func h264Set(_ fd: CMFormatDescription, _ i: Int) -> [UInt8]? {
        var p: UnsafePointer<UInt8>?, size = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                                                                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
        return Array(UnsafeBufferPointer(start: p, count: size))
    }

    private static func hevcSet(_ fd: CMFormatDescription, _ i: Int) -> [UInt8]? {
        var p: UnsafePointer<UInt8>?, size = 0
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                                                                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
        return Array(UnsafeBufferPointer(start: p, count: size))
    }

    /// Đổi độ dài NAL 1/2 byte sang 4 byte (bộ giải mã của app dùng 4 byte).
    private static func relength(_ b: [UInt8], _ n: Int) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(b.count + 64)
        var i = 0
        while i + n <= b.count {
            var len = 0
            for k in 0..<n { len = len << 8 | Int(b[i + k]) }
            i += n
            guard i + len <= b.count else { break }
            out += [UInt8(len >> 24 & 255), UInt8(len >> 16 & 255), UInt8(len >> 8 & 255), UInt8(len & 255)]
            out += b[i..<(i + len)]
            i += len
        }
        return out
    }

    /// Ghép: bỏ khung iPad ghi trong khoảng đã có hình iPhone (sau khoảng đó chờ khung gốc), thêm khung iPhone, sắp theo giờ.
    static func merge(base: [RecFrame], phone: [RecFrame]) -> [RecFrame] {
        guard !phone.isEmpty else { return base }
        // Gom các đoạn liền nhau của hình iPhone
        var ranges = [(Int64, Int64)]()
        for f in phone {
            if let l = ranges.last, f.wallUs <= l.1 + 100_000 { ranges[ranges.count - 1].1 = max(l.1, f.wallUs) } else { ranges.append((f.wallUs, f.wallUs)) }
        }
        func covered(_ w: Int64) -> Bool { ranges.contains { w >= $0.0 - 8_000 && w <= $0.1 + 40_000 } }
        var all = [RecFrame]()
        all.reserveCapacity(base.count + phone.count)
        var waitKey = false
        for f in base {
            if covered(f.wallUs) { waitKey = true; continue }
            if waitKey && !f.key { continue }
            waitKey = false
            all.append(f)
        }
        all += phone
        all.sort { $0.wallUs < $1.wallUs }
        // Đoạn phải bắt đầu bằng khung gốc
        if let k = all.firstIndex(where: { $0.key }) { all.removeFirst(k) }
        return all
    }
}

/// Vạch đã căn của camera vạch: 2 điểm trên hình gốc (0…1) + phía TRONG sân (+1 / −1, dấu tích chéo).
struct PadLine: Equatable {
    let a: CGPoint
    let b: CGPoint
    let inSign: Int

    init(a: CGPoint, b: CGPoint, inSign: Int) { self.a = a; self.b = b; self.inSign = inSign }

    init?(_ any: Any?) {
        guard let o = any as? [String: Any], let p = o["pts"] as? [NSNumber], p.count == 4,
              let i = (o["in"] as? NSNumber)?.intValue, i == 1 || i == -1 else { return nil }
        a = CGPoint(x: p[0].doubleValue, y: p[1].doubleValue)
        b = CGPoint(x: p[2].doubleValue, y: p[3].doubleValue)
        inSign = i
    }
}

/// 1 lần bóng nảy gần vạch do iPhone dò (thử nghiệm — trọng tài vẫn là người quyết định).
struct PadBounce: Equatable {
    /// Giờ iPad (µs, cùng đồng hồ với khung VAR).
    let us: Int64
    /// Điểm chạm đất trên hình gốc (0…1) và bán kính bóng (theo bề ngang hình).
    let p: CGPoint
    let r: CGFloat
    /// Khoảng cách điểm chạm tới TÂM vạch (cm), dương = về phía ngoài sân.
    let dCm: Double
    /// "in" / "out" / "close".
    let verdict: String
    /// "cao" / "vừa" / "thấp".
    let conf: String

    init?(_ o: [String: Any], offUs: Int64) {
        guard let ms = (o["ms"] as? NSNumber)?.int64Value, let x = (o["x"] as? NSNumber)?.doubleValue,
              let y = (o["y"] as? NSNumber)?.doubleValue else { return nil }
        us = ms * 1000 + offUs
        p = CGPoint(x: x, y: y)
        r = CGFloat((o["r"] as? NSNumber)?.doubleValue ?? 0.004)
        dCm = (o["dCm"] as? NSNumber)?.doubleValue ?? 0
        verdict = o["verdict"] as? String ?? "close"
        conf = o["conf"] as? String ?? "thấp"
    }

    var title: String { verdict == "in" ? "TRONG" : verdict == "out" ? "NGOÀI" : "SÁT VẠCH" }

    /// Khoảng cách tới MÉP NGOÀI vạch (cm): âm = chạm / trong vạch.
    var edgeCm: Double { dCm - 2.5 }
}
