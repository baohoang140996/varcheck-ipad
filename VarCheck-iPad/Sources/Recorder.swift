import Foundation

/// 1 file của bộ ghi vòng. File bị gỡ tên khỏi ổ ngay khi mở: dữ liệu sống tới khi không còn ai dùng
/// (bộ ghi đã xoay qua VÀ màn VAR đã đóng), app có sập thì macOS cũng tự trả chỗ trống.
final class RecFile {
    let fd: Int32
    private(set) var size: off_t = 0

    init?(dir: URL) {
        let path = dir.appendingPathComponent("seg-\(UUID().uuidString)").path
        fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return nil }
        unlink(path)
    }
    deinit { if fd >= 0 { close(fd) } }

    func append(_ b: [UInt8]) -> off_t? {
        let at = size
        var done = 0
        while done < b.count {
            let n = b.withUnsafeBytes { pwrite(fd, $0.baseAddress! + done, b.count - done, at + off_t(done)) }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            done += n
        }
        size = at + off_t(b.count)
        return at
    }
}

/// 1 khung đã ghi (dữ liệu gốc từ iPhone, không nén lại).
struct RecFrame {
    let file: RecFile
    let offset: off_t
    let size: Int
    let wallUs: Int64
    let key: Bool
    let format: VideoFormat

    func read() -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: size)
        var done = 0
        while done < size {
            let n = b.withUnsafeMutableBytes { pread(file.fd, $0.baseAddress! + done, size - done, offset + off_t(done)) }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            done += n
        }
        return b
    }
}

/// Ghi vòng 1 camera ra ổ cứng, tách hẳn khỏi live và VAR.
final class RingRecorder {
    private struct Segment {
        let file: RecFile
        var frames: [RecFrame] = []
    }
    private let q: DispatchQueue
    private let dir: URL
    private let keepUs: Int64
    private let segments = Locked([Segment]())
    private let failure = Locked<String?>(nil)
    private var last: Int64 = .min
    private static let segmentUs: Int64 = 10_000_000

    var error: String? { failure.value }

    init(name: String, dir: URL, keepUs: Int64) {
        q = DispatchQueue(label: "rec.\(name)", qos: .userInitiated)
        self.dir = dir
        self.keepUs = keepUs
    }

    func append(_ avcc: [UInt8], format: VideoFormat, key: Bool, wallUs: Int64) {
        q.async { self.write(avcc, format, key, wallUs) }
    }

    private func write(_ avcc: [UInt8], _ format: VideoFormat, _ key: Bool, _ wall: Int64) {
        let t = max(wall, last == .min ? wall : last + 1) // giờ luôn tăng, kể cả lúc camera nối lại
        let start = segments.with { $0.last?.frames.first?.wallUs }
        if start == nil || (key && t - start! >= Self.segmentUs) {
            guard key else { return }
            guard let f = RecFile(dir: dir) else {
                fail("Không ghi được ra ổ cứng (\(String(cString: strerror(errno))))")
                return
            }
            segments.with { $0.append(Segment(file: f)) }
        }
        guard let file = segments.with({ $0.last?.file }) else { return }
        guard let at = file.append(avcc) else {
            fail("Ổ cứng đầy hoặc lỗi ghi (\(String(cString: strerror(errno))))")
            return
        }
        last = t
        failure.value = nil
        let fr = RecFrame(file: file, offset: at, size: avcc.count, wallUs: t, key: key, format: format)
        segments.with { s in
            guard !s.isEmpty else { return }
            s[s.count - 1].frames.append(fr)
            while s.count > 1, let next = s[1].frames.first, t - next.wallUs > keepUs { s.removeFirst() }
        }
    }

    private func fail(_ s: String) {
        if failure.value != s { Log.write("ghi vòng", s) }
        failure.value = s
    }

    /// Các khung trong [windowUs] gần nhất, bắt đầu bằng khung khoá. Việc ghi vẫn chạy tiếp.
    func snapshot(windowUs: Int64) -> [RecFrame] {
        let all = segments.with { s in s.flatMap { $0.frames } }
        guard let end = all.last?.wallUs else { return [] }
        let from = all.lastIndex { $0.key && $0.wallUs <= end - windowUs } ?? all.firstIndex { $0.key } ?? 0
        return Array(all[from...])
    }

    var bufferedUs: Int64 {
        segments.with { s in
            guard let a = s.first?.frames.first, let b = s.last?.frames.last else { return 0 }
            return b.wallUs - a.wallUs
        }
    }
}
