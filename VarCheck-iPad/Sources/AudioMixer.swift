import AVFoundation
import Foundation
import VarCheckCore

/// Tiếng của live: giải mã micro từng camera, đặt đúng chỗ theo giờ quay (48 kHz), trộn rồi nén lại thành 1 luồng liền.
/// Theo hình: camera đang lên sóng to dần, camera cũ nhỏ dần trong 50 ms. Trộn: cộng các micro được chọn.
final class AudioMixer {
    enum Mode: Equatable {
        case off, follow
        case mix(Set<Int>)
    }

    private final class Source {
        let config: [UInt8]
        let format: AVAudioFormat
        let decoder: AVAudioConverter
        var ring = [Float](repeating: 0, count: AudioMixer.ring)
        var next: Int64?
        var gain: Float = 0

        init?(_ a: SDPInfo.Audio, _ pcm: AVAudioFormat) {
            let ch = a.config.count > 1 ? UInt32(a.config[1] >> 3 & 0x0F) : 1
            var d = AudioStreamBasicDescription(
                mSampleRate: Double(a.rate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: max(1, min(2, ch)), mBitsPerChannel: 0, mReserved: 0)
            guard let f = AVAudioFormat(streamDescription: &d), let c = AVAudioConverter(from: f, to: pcm) else { return nil }
            c.downmix = true
            config = a.config
            format = f
            decoder = c
        }
    }

    private static let ring = 96_000
    /// Nối tiếp đoạn trước khi lệch dưới mức này (mạng rung), quá thì đặt lại theo giờ.
    private static let resync: Int64 = 48 * 40
    /// Chờ tiếng mọi camera tới rồi mới trộn. Phải nhỏ hơn độ trễ PROGRAM (300 ms).
    private static let waitUs: Int64 = 200_000

    private let q = DispatchQueue(label: "audio.mix", qos: .userInteractive)
    private let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    private let wanted = Locked((mode: Mode.follow, active: 0))
    private let running = Locked(false)
    // Chỉ dùng trên [q]
    private var sources = [Int: Source]()
    private var out: (([UInt8], Int64) -> Void)?
    private var emitted: Int64?
    private var pending = [Float]()
    private var pendingAt: Int64 = 0
    private var encoder: AVAudioConverter?
    private var packets: Int64 = 0
    private var base: Int64?
    private var timer: DispatchSourceTimer?

    func set(mode: Mode) { wanted.with { $0.mode = mode } }
    func set(active: Int) { wanted.with { $0.active = active } }

    func start(_ emit: @escaping ([UInt8], Int64) -> Void) {
        running.value = true
        q.async {
            self.reset()
            self.out = emit
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: self.q)
            t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.pump() }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        running.value = false
        q.async {
            self.timer?.cancel()
            self.timer = nil
            self.out = nil
            self.reset()
        }
    }

    private func reset() {
        sources = [:]
        emitted = nil
        pending = []
        encoder = nil
        base = nil
        packets = 0
    }

    /// 1 gói AAC của camera [i], [t] = giờ quay (µs, đã bù đồng bộ).
    func add(_ i: Int, _ aac: [UInt8], _ a: SDPInfo.Audio, at t: Int64) {
        guard running.value else { return }
        q.async { self.decode(i, aac, a, t) }
    }

    private func decode(_ i: Int, _ aac: [UInt8], _ a: SDPInfo.Audio, _ t: Int64) {
        guard let from = emitted, !aac.isEmpty else { return }
        if sources[i]?.config != a.config { sources[i] = Source(a, pcm) }
        guard let s = sources[i], let o = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 8192) else { return }
        let b = AVAudioCompressedBuffer(format: s.format, packetCapacity: 1, maximumPacketSize: aac.count)
        aac.withUnsafeBytes { b.data.copyMemory(from: $0.baseAddress!, byteCount: aac.count) }
        b.byteLength = UInt32(aac.count)
        b.packetCount = 1
        b.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(aac.count))
        var fed = false
        var err: NSError?
        _ = s.decoder.convert(to: o, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true
            st.pointee = .haveData
            return b
        }
        guard err == nil, o.frameLength > 0, let p = o.floatChannelData?[0] else { return }
        var idx = t * 48 / 1000
        if let n = s.next, abs(idx - n) < Self.resync { idx = n }
        let n = Int64(o.frameLength)
        s.next = idx + n
        for k in 0..<n where idx + k >= from && idx + k < from + Int64(Self.ring) {
            s.ring[Int((idx + k) % Int64(Self.ring))] = p[Int(k)]
        }
    }

    private func pump() {
        let target = (nowUs() - Self.waitUs) * 48 / 1000
        guard let from = emitted, target - from < Int64(Self.ring) / 2 else {
            // Bắt đầu, hoặc máy vừa kẹt quá lâu: đặt lại mốc
            for s in sources.values { s.ring = [Float](repeating: 0, count: Self.ring); s.next = nil }
            emitted = target
            pending = []
            base = nil
            return
        }
        guard target > from else { return }
        let w = wanted.value
        let n = Int(target - from)
        var o = [Float](repeating: 0, count: n)
        var loud: Float = 1
        if case .mix(let ids) = w.mode { loud = 1 / Float(max(1, ids.filter { sources[$0] != nil }.count)).squareRoot() }
        for (i, s) in sources {
            let goal: Float
            switch w.mode {
            case .off: goal = 0
            case .follow: goal = i == w.active ? 1 : 0
            case .mix(let ids): goal = ids.contains(i) ? loud : 0
            }
            for k in 0..<n {
                let r = Int((from + Int64(k)) % Int64(Self.ring))
                if s.gain != goal { s.gain = s.gain < goal ? min(goal, s.gain + 1 / 2400) : max(goal, s.gain - 1 / 2400) }
                o[k] += s.ring[r] * s.gain
                s.ring[r] = 0
            }
        }
        emitted = target
        if pending.isEmpty { pendingAt = from }
        pending.append(contentsOf: o)
        while pending.count >= 1024 {
            encode(Array(pending[0..<1024]), at: pendingAt)
            pending.removeFirst(1024)
            pendingAt += 1024
        }
    }

    private func encode(_ x: [Float], at idx: Int64) {
        if base == nil {
            var d = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
            guard let f = AVAudioFormat(streamDescription: &d), let c = AVAudioConverter(from: pcm, to: f) else { return }
            c.bitRate = 96_000
            encoder = c
            base = idx
            packets = 0
        }
        guard let c = encoder, let base, let b = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1024) else { return }
        b.frameLength = 1024
        for k in 0..<1024 { b.floatChannelData![0][k] = max(-0.98, min(0.98, x[k])) }
        let o = AVAudioCompressedBuffer(format: c.outputFormat, packetCapacity: 4, maximumPacketSize: max(1, c.maximumOutputPacketSize))
        var fed = false
        var err: NSError?
        _ = c.convert(to: o, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true
            st.pointee = .haveData
            return b
        }
        guard err == nil, let desc = o.packetDescriptions else { return }
        // Bộ nén AAC ra chậm hơn tiếng vào đúng số mẫu mồi → trừ đi cho khớp miệng
        let prime = Int64(c.primeInfo.leadingFrames)
        for p in 0..<Int(o.packetCount) {
            let at = base + packets * 1024 - prime
            packets += 1
            let raw = o.data.advanced(by: Int(desc[p].mStartOffset)).assumingMemoryBound(to: UInt8.self)
            out?(Array(UnsafeBufferPointer(start: raw, count: Int(desc[p].mDataByteSize))), at * 1000 / 48)
        }
    }
}
