import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

/// Đồng hồ chung của cả app (µs, không bị đổi khi chỉnh giờ máy).
func nowUs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1000) }

/// Biến dùng chung giữa các luồng.
final class Locked<T> {
    private var v: T
    private let l = NSLock()
    init(_ v: T) { self.v = v }
    @discardableResult
    func with<R>(_ f: (inout T) -> R) -> R {
        l.lock()
        defer { l.unlock() }
        return f(&v)
    }
    var value: T {
        get { with { $0 } }
        set { with { $0 = newValue } }
    }
}

enum Log {
    static let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Nhat-ky")
    private static let q = DispatchQueue(label: "log", qos: .utility)
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private static let file: FileHandle? = {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("varcheck-\(fmt.string(from: Date()).prefix(10)).log")
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: u)
        _ = try? h?.seekToEnd()
        return h
    }()
    static let echo = CommandLine.arguments.contains("--selftest")

    static func write(_ tag: String, _ s: String) {
        let at = Date()
        q.async {
            let line = "\(fmt.string(from: at)) [\(tag)] \(s)\n"
            try? file?.write(contentsOf: Data(line.utf8))
            if echo { FileHandle.standardError.write(Data(line.utf8)) }
        }
    }
}

/// SPS/PPS + mô tả định dạng cho VideoToolbox.
final class VideoFormat {
    let vps: [UInt8]
    let sps: [UInt8]
    let pps: [UInt8]
    let desc: CMVideoFormatDescription
    let width: Int
    let height: Int

    /// [vps] khác rỗng = H.265.
    init?(vps: [UInt8] = [], sps: [UInt8], pps: [UInt8]) {
        guard sps.count > 4, !pps.isEmpty else { return nil }
        var f: CMFormatDescription?
        let st: OSStatus = !vps.isEmpty ? vps.withUnsafeBufferPointer { v in
            sps.withUnsafeBufferPointer { s in
                pps.withUnsafeBufferPointer { p in
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: 3,
                        parameterSetPointers: [v.baseAddress!, s.baseAddress!, p.baseAddress!],
                        parameterSetSizes: [v.count, s.count, p.count], nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
                }
            }
        } : sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let ptrs: [UnsafePointer<UInt8>] = [s.baseAddress!, p.baseAddress!]
                let sizes: [Int] = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &f)
            }
        }
        guard st == noErr, let f else { return nil }
        let d = CMVideoFormatDescriptionGetDimensions(f)
        self.vps = vps
        self.sps = sps
        self.pps = pps
        desc = f
        width = Int(d.width)
        height = Int(d.height)
    }

    func sample(_ avcc: [UInt8], ptsUs: Int64) -> CMSampleBuffer? {
        guard !avcc.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block else { return nil }
        let st = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard st == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var size = avcc.count
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &out) == noErr else { return nil }
        return out
    }
}

/// Giải mã H.264 bằng chip. Gọi từ 1 luồng; kết quả về qua [onFrame] (luồng của VideoToolbox, hoặc ngay tại chỗ khi sync).
final class H264Decoder {
    private var session: VTDecompressionSession?
    private var format: VideoFormat?
    private var waitKey = true
    private let broken = Locked(false)
    private let sync: Bool
    private let onFrame: (CVPixelBuffer, Int64) -> Void
    private let errors = Locked(0)
    var errorCount: Int { errors.value }

    init(sync: Bool, onFrame: @escaping (CVPixelBuffer, Int64) -> Void) {
        self.sync = sync
        self.onFrame = onFrame
    }
    deinit { close() }

    func close() {
        if let s = session {
            VTDecompressionSessionWaitForAsynchronousFrames(s)
            VTDecompressionSessionInvalidate(s)
        }
        session = nil
        format = nil
        waitKey = true
    }

    func decode(_ avcc: [UInt8], format f: VideoFormat, key: Bool, timeUs: Int64) {
        if broken.with({ b -> Bool in defer { b = false }; return b }) { close() }
        if format !== f {
            if let s = session, VTDecompressionSessionCanAcceptFormatDescription(s, formatDescription: f.desc) {
                format = f
            } else {
                close()
                open(f)
            }
        }
        guard let s = session else { return }
        if waitKey {
            guard key else { return }
            waitKey = false
        }
        guard let sb = f.sample(avcc, ptsUs: timeUs) else { return }
        let st = VTDecompressionSessionDecodeFrame(
            s, sampleBuffer: sb, flags: sync ? [] : [._EnableAsynchronousDecompression], infoFlagsOut: nil
        ) { [weak self] status, _, image, pts, _ in
            guard let self else { return }
            if status == noErr, let image {
                self.onFrame(image, CMTimeConvertScale(pts, timescale: 1_000_000, method: .default).value)
            } else if status != noErr {
                self.errors.with { $0 += 1 }
                // -12909: khung thiếu tham chiếu, tự hết ở khung khoá sau; còn lại mở lại bộ giải mã
                if status != kVTVideoDecoderBadDataErr { self.broken.value = true }
            }
        }
        if st != noErr {
            errors.with { $0 += 1 }
            if st == kVTInvalidSessionErr || st == kVTVideoDecoderMalfunctionErr { broken.value = true }
            waitKey = true
        }
    }

    private func open(_ f: VideoFormat) {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: f.desc, decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else {
            errors.with { $0 += 1 }
            Log.write("giải mã", "không mở được bộ giải mã: \(st)")
            return
        }
        if !sync { VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
        session = s
        format = f
        waitKey = true
    }
}

struct OutputSpec: Equatable {
    var width = 1920
    var height = 1080
    var fps = 60
    var bitrate = 9_000_000
}

/// Nén hình PROGRAM thành H.264 cho live.
final class H264Encoder {
    struct Frame {
        let avcc: [UInt8]
        let key: Bool
        let timeUs: Int64
        let sps: [UInt8]?
        let pps: [UInt8]?
    }
    private let session: VTCompressionSession
    private let wantKey = Locked(true)
    private let pending = Locked(0)
    private let onFrame: (Frame) -> Void

    init?(_ o: OutputSpec, onFrame: @escaping (Frame) -> Void) {
        var s: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(o.width), height: Int32(o.height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else {
            Log.write("nén hình", "không mở được bộ nén: \(st)")
            return nil
        }
        session = s
        self.onFrame = onFrame
        let props: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_RealTime, true),
            (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, o.bitrate),
            (kVTCompressionPropertyKey_DataRateLimits, [o.bitrate * 3 / 16, 1]), // tối đa 1,5 lần mức trung bình (byte / giây)
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, o.fps * 2),
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 2),
            (kVTCompressionPropertyKey_ExpectedFrameRate, o.fps),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (k, v) in props {
            let r = VTSessionSetProperty(s, key: k, value: v as CFTypeRef)
            if r != noErr { Log.write("nén hình", "\(k): \(r)") }
        }
        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func forceKey() { wantKey.value = true }

    /// false = bộ nén đang nghẽn, khung này bỏ qua.
    func encode(_ pb: CVPixelBuffer, timeUs: Int64) -> Bool {
        guard pending.value < 8 else { return false }
        let key = wantKey.with { k -> Bool in defer { k = false }; return k }
        pending.with { $0 += 1 }
        let props: [CFString: Any]? = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] : nil
        let st = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pb, presentationTimeStamp: CMTime(value: timeUs, timescale: 1_000_000),
            duration: .invalid, frameProperties: props as CFDictionary?, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard let self else { return }
            self.pending.with { $0 -= 1 }
            guard status == noErr, let sample else {
                if key { self.wantKey.value = true }
                return
            }
            self.deliver(sample, timeUs)
        }
        if st != noErr {
            pending.with { $0 -= 1 }
            if key { wantKey.value = true }
        }
        return st == noErr
    }

    private func deliver(_ sb: CMSampleBuffer, _ timeUs: Int64) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        let n = CMBlockBufferGetDataLength(block)
        guard n > 0 else { return }
        var data = [UInt8](repeating: 0, count: n)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: &data) == noErr else { return }
        var key = true
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]], let f = a.first {
            key = !((f[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        }
        var sets = [[UInt8]]()
        if key, let d = CMSampleBufferGetFormatDescription(sb) {
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    d, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p {
                    sets.append(Array(UnsafeBufferPointer(start: p, count: size)))
                }
            }
        }
        onFrame(Frame(avcc: data, key: key, timeUs: timeUs, sps: sets.first, pps: sets.count > 1 ? sets[1] : nil))
    }
}

/// 1 gói AAC im lặng đúng tần số của camera (chèn vào chỗ camera mất tiếng).
func silentAAC(rate: Int) -> [UInt8] {
    var d = AudioStreamBasicDescription(
        mSampleRate: Double(rate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
        mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
    guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false),
          let aac = AVAudioFormat(streamDescription: &d),
          let conv = AVAudioConverter(from: pcm, to: aac),
          let zero = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1024) else { return [] }
    zero.frameLength = 1024
    if let p = zero.floatChannelData { p[0].update(repeating: 0, count: 1024) }
    var last = [UInt8]()
    for _ in 0..<6 {
        let out = AVAudioCompressedBuffer(format: aac, packetCapacity: 1, maximumPacketSize: max(1, conv.maximumOutputPacketSize))
        var err: NSError?
        let st = conv.convert(to: out, error: &err) { _, s in
            s.pointee = .haveData
            return zero
        }
        guard st == .haveData, out.byteLength > 0 else { continue }
        last = Array(UnsafeBufferPointer(start: out.data.assumingMemoryBound(to: UInt8.self), count: Int(out.byteLength)))
    }
    return last
}
