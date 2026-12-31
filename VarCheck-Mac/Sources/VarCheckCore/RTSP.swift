import CryptoKit
import Foundation

public struct ProtocolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}

public struct RTSPResponse {
    public let status: Int
    /// Tên header viết thường.
    public let headers: [String: String]
    public let body: String
}

/// Tách luồng RTSP/TCP: câu trả lời dạng chữ và gói RTP xen kẽ ('$' + kênh + độ dài).
public final class RTSPDemuxer {
    public enum Event {
        case response(RTSPResponse)
        case packet(channel: UInt8, data: [UInt8])
    }

    private var buf = [UInt8]()
    public init() {}

    public func feed(_ bytes: [UInt8]) throws -> [Event] {
        buf.append(contentsOf: bytes)
        var out = [Event]()
        var i = 0
        let n = buf.count
        while i < n {
            if buf[i] == 0x24 {
                guard n - i >= 4 else { break }
                let len = Int(buf[i + 2]) << 8 | Int(buf[i + 3])
                guard n - i >= 4 + len else { break }
                out.append(.packet(channel: buf[i + 1], data: Array(buf[(i + 4)..<(i + 4 + len)])))
                i += 4 + len
                continue
            }
            guard buf[i] == 0x52 else { throw ProtocolError("Dữ liệu RTSP lạc nhịp") } // 'R'
            guard let end = RTSPDemuxer.headerEnd(buf, from: i) else {
                if n - i > 32_768 { throw ProtocolError("Header RTSP quá dài") }
                break
            }
            var lines = String(decoding: buf[i..<end], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            var headers = [String: String]()
            for l in lines {
                guard let c = l.firstIndex(of: ":") else { continue }
                let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
                // Camera gửi nhiều kiểu xác thực: giữ hết, mỗi kiểu 1 dòng
                headers[k] = k == "www-authenticate" && headers[k] != nil ? headers[k]! + "\n" + v : v
            }
            let len = max(0, Int(headers["content-length"] ?? "") ?? 0)
            guard len < 1_000_000 else { throw ProtocolError("Trả lời RTSP quá dài") }
            guard n >= end + 4 + len else { break }
            let body = String(decoding: buf[(end + 4)..<(end + 4 + len)], as: UTF8.self)
            let status = first.count > 1 ? Int(first[1]) ?? 0 : 0
            out.append(.response(RTSPResponse(status: status, headers: headers, body: body)))
            i = end + 4 + len
        }
        buf.removeFirst(i)
        return out
    }

    private static func headerEnd(_ b: [UInt8], from: Int) -> Int? {
        var i = from
        while i + 3 < b.count {
            if b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10 { return i }
            i += 1
        }
        return nil
    }
}

/// Trả lời đòi đăng nhập của camera Imou/Dahua (Digest MD5, hoặc Basic).
public struct RTSPAuth {
    private let digest: Bool
    private let realm: String
    private let nonce: String
    private let qop: Bool
    private var count = 0

    public init?(_ header: String) {
        let lines = header.components(separatedBy: "\n")
        guard let l = lines.first(where: { $0.lowercased().hasPrefix("digest") }) ?? lines.first(where: { $0.lowercased().hasPrefix("basic") }) else { return nil }
        digest = l.lowercased().hasPrefix("digest")
        func value(_ k: String) -> String {
            guard let r = l.range(of: "\(k)=\"", options: .caseInsensitive), let e = l[r.upperBound...].firstIndex(of: "\"") else { return "" }
            return String(l[r.upperBound..<e])
        }
        realm = value("realm")
        nonce = value("nonce")
        qop = l.range(of: "qop=", options: .caseInsensitive) != nil
        if digest && nonce.isEmpty { return nil }
    }

    public mutating func header(method: String, uri: String, user: String, password: String, cnonce: String = "0a4f113b") -> String {
        if !digest { return "Authorization: Basic " + Data("\(user):\(password)".utf8).base64EncodedString() }
        func md5(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        let a = md5("\(user):\(realm):\(password)"), b = md5("\(method):\(uri)")
        var s = "Authorization: Digest username=\"\(user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\", "
        if qop {
            count += 1
            let nc = String(format: "%08x", count)
            s += "response=\"\(md5("\(a):\(nonce):\(nc):\(cnonce):auth:\(b)"))\", qop=auth, nc=\(nc), cnonce=\"\(cnonce)\""
        } else {
            s += "response=\"\(md5("\(a):\(nonce):\(b)"))\""
        }
        return s
    }
}

/// Phần cần dùng trong SDP của camera.
public struct SDPInfo: Equatable {
    public struct Audio: Equatable {
        public var pt: UInt8
        public var rate: Int
        public var config: [UInt8]
        public var control: String
    }
    public var videoPt: UInt8 = 96
    public var videoControl = ""
    public var hevc = false
    public var vps: [UInt8]?
    public var sps: [UInt8]?
    public var pps: [UInt8]?
    public var audio: Audio?

    public init?(_ sdp: String) {
        var media = ""
        var hasVideo = false
        for raw in sdp.components(separatedBy: "\n") {
            let l = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if l.hasPrefix("m=") {
                let p = l.dropFirst(2).split(separator: " ")
                media = p.first.map { String($0) } ?? ""
                let pt: UInt8 = p.count > 3 ? (UInt8(p[3]) ?? 0) : 0
                if media == "video" { videoPt = pt }
                if media == "audio" { audio = Audio(pt: pt, rate: 48_000, config: [], control: "") }
            } else if l.hasPrefix("a=control:") {
                let v = String(l.dropFirst("a=control:".count))
                if media == "video" { videoControl = v } else if media == "audio" { audio?.control = v }
            } else if l.hasPrefix("a=rtpmap:") {
                let spec = (l.split(separator: " ").last ?? "").split(separator: "/").map { String($0) }
                if media == "video" {
                    let e = spec.first?.uppercased() ?? ""
                    hevc = e == "H265" || e == "HEVC"
                    hasVideo = hevc || e == "H264"
                }
                if media == "audio" {
                    if spec.first?.lowercased() == "mpeg4-generic" {
                        audio?.rate = spec.count > 1 ? (Int(spec[1]) ?? 48_000) : 48_000
                    } else {
                        audio = nil
                    }
                }
            } else if l.hasPrefix("a=fmtp:"), let sp = l.firstIndex(of: " ") {
                for kv in l[sp...].split(separator: ";") {
                    let t = kv.trimmingCharacters(in: .whitespaces)
                    guard let eq = t.firstIndex(of: "=") else { continue }
                    let k = t[..<eq].lowercased()
                    let v = String(t[t.index(after: eq)...])
                    if media == "video" && ["sprop-vps", "sprop-sps", "sprop-pps"].contains(k) {
                        let d = Data(base64Encoded: v).map { [UInt8]($0) }
                        if k == "sprop-vps" { vps = d } else if k == "sprop-sps" { sps = d } else { pps = d }
                    } else if media == "video" && k == "sprop-parameter-sets" {
                        let sets = v.split(separator: ",").compactMap { Data(base64Encoded: String($0)) }
                        if sets.count >= 2 { sps = [UInt8](sets[0]); pps = [UInt8](sets[1]) }
                    } else if media == "audio" && k == "config" {
                        audio?.config = SDPInfo.hex(v)
                    }
                }
            }
        }
        if audio?.config.isEmpty == true || audio?.rate == 0 { audio = nil }
        if !hasVideo { return nil }
    }

    static func hex(_ s: String) -> [UInt8] {
        let c = Array(s)
        return stride(from: 0, to: c.count - 1, by: 2).compactMap { UInt8(String(c[$0...($0 + 1)]), radix: 16) }
    }
}

/// Đổi mốc RTP của camera sang đồng hồ máy này bằng "đường bao dưới" của (giờ tới − mốc RTP):
/// gói tới nhanh nhất cho biết độ lệch thật, trễ Wi-Fi chập chờn bị loại.
public struct ClockEnvelope {
    private let rate: Double
    private var lastTs: UInt32?
    private var ext: Int64 = 0
    private var offset: Double?
    private var lastArrival: Int64 = 0

    public init(rate: Int) { self.rate = Double(rate) }

    public mutating func wallUs(ts: UInt32, arrivalUs: Int64) -> Int64 {
        if let l = lastTs { ext += Int64(Int32(bitPattern: ts &- l)) }
        lastTs = ts
        let rtp = Double(ext) * 1_000_000 / rate
        let cand = Double(arrivalUs) - rtp
        var o = offset ?? cand
        if offset != nil {
            // Cho nhích lên 1 ms mỗi giây để theo kịp 2 đồng hồ trôi khác nhau
            o += Double(arrivalUs - lastArrival) / 1000
            if cand < o || cand - o > 3_000_000 { o = cand }
        }
        offset = o
        lastArrival = arrivalUs
        return Int64((o + rtp).rounded())
    }
}

public struct AccessUnit {
    public var nals: [[UInt8]] = []
    public var ts: UInt32 = 0
    public var wallUs: Int64 = 0
    public var key = false
    public var hevc = false

    public init(hevc: Bool = false) { self.hevc = hevc }

    public func type(_ n: [UInt8]) -> UInt8 { hevc ? n[0] >> 1 & 0x3F : n[0] & 0x1F }

    /// Dạng VideoToolbox / FLV cần: mỗi NAL kèm 4 byte độ dài; bỏ SPS/PPS/SEI/AUD.
    public var avcc: [UInt8] {
        var o = [UInt8]()
        o.reserveCapacity(nals.reduce(0) { $0 + $1.count + 4 })
        for n in nals where hevc ? type(n) < 32 : (1...5).contains(type(n)) {
            o.append(contentsOf: bigEndian(n.count, 4))
            o.append(contentsOf: n)
        }
        return o
    }
    public func parameterSet(_ type: UInt8) -> [UInt8]? { nals.last { self.type($0) == type } }
}

/// [n] byte của [v], byte lớn trước.
public func bigEndian(_ v: Int, _ n: Int) -> [UInt8] {
    var o = [UInt8]()
    for i in stride(from: (n - 1) * 8, through: 0, by: -8) { o.append(UInt8(truncatingIfNeeded: v >> i)) }
    return o
}

/// Phần đầu gói RTP đã tách.
public struct RTPPacket {
    public let pt: UInt8
    public let marker: Bool
    public let ts: UInt32
    public let payload: [UInt8]

    public init?(_ p: [UInt8]) {
        guard p.count > 12, p[0] & 0xC0 == 0x80 else { return nil }
        var o = 12 + Int(p[0] & 0x0F) * 4
        if p[0] & 0x10 != 0 {
            guard p.count >= o + 4 else { return nil }
            o += 4 + (Int(p[o + 2]) << 8 | Int(p[o + 3])) * 4
        }
        let e = p[0] & 0x20 != 0 ? p.count - Int(p[p.count - 1]) : p.count
        guard o < e else { return nil }
        pt = p[1] & 0x7F
        marker = p[1] & 0x80 != 0
        ts = p[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        payload = Array(p[o..<e])
    }
}

/// Ghép gói RTP H.264 (NAL đơn, STAP-A, FU-A) hoặc H.265 (NAL đơn, AP, FU) thành từng khung hình.
public final class H264Assembler {
    private let hevc: Bool
    private var au: AccessUnit
    private var fragment: [UInt8]?
    private var clock = ClockEnvelope(rate: 90_000)

    public init(hevc: Bool = false) {
        self.hevc = hevc
        au = AccessUnit(hevc: hevc)
    }

    public func push(_ r: RTPPacket, arrivalUs: Int64) -> [AccessUnit] {
        var out = [AccessUnit]()
        if r.ts != au.ts { flush(&out) }
        let wall = clock.wallUs(ts: r.ts, arrivalUs: arrivalUs)
        if au.nals.isEmpty { au.ts = r.ts; au.wallUs = wall }
        let p = r.payload
        if hevc {
            if p.count > 2 { push265(p) }
            if r.marker { flush(&out) }
            return out
        }
        switch p[0] & 0x1F {
        case 1...23:
            add(p)
        case 24:
            var k = 1
            while k + 2 <= p.count {
                let n = Int(p[k]) << 8 | Int(p[k + 1])
                k += 2
                guard n > 0, k + n <= p.count else { break }
                add(Array(p[k..<(k + n)]))
                k += n
            }
        case 28:
            guard p.count > 2 else { break }
            if p[1] & 0x80 != 0 { fragment = [(p[0] & 0xE0) | (p[1] & 0x1F)] }
            fragment?.append(contentsOf: p[2...])
            if p[1] & 0x40 != 0, let f = fragment { add(f); fragment = nil }
        default:
            break
        }
        if r.marker { flush(&out) }
        return out
    }

    private func push265(_ p: [UInt8]) {
        switch p[0] >> 1 & 0x3F {
        case ..<48: add(p)
        case 48:
            var k = 2
            while k + 2 <= p.count {
                let n = Int(p[k]) << 8 | Int(p[k + 1])
                k += 2
                guard n > 2, k + n <= p.count else { break }
                add(Array(p[k..<(k + n)]))
                k += n
            }
        case 49:
            guard p.count > 3 else { break }
            if p[2] & 0x80 != 0 { fragment = [(p[0] & 0x81) | (p[2] & 0x3F) << 1, p[1]] }
            fragment?.append(contentsOf: p[3...])
            if p[2] & 0x40 != 0, let f = fragment { add(f); fragment = nil }
        default: break
        }
    }

    private func add(_ n: [UInt8]) {
        au.nals.append(n)
        let t = au.type(n)
        if hevc ? (16...21).contains(t) : t == 5 { au.key = true }
    }

    private func flush(_ out: inout [AccessUnit]) {
        if !au.nals.isEmpty { out.append(au) }
        au = AccessUnit(hevc: hevc)
        fragment = nil
    }
}

/// Tách các khung AAC trong 1 gói RTP (RFC 3640, AAC-hbr: 13 bit độ dài + 3 bit thứ tự).
public func aacUnits(_ b: [UInt8]) -> [[UInt8]] {
    guard b.count > 4 else { return [] }
    let count = (Int(b[0]) << 8 | Int(b[1])) / 16
    var pos = 2 + count * 2
    var out = [[UInt8]]()
    for i in 0..<count {
        guard 3 + i * 2 < b.count else { break }
        let size = (Int(b[2 + i * 2]) << 8 | Int(b[3 + i * 2])) >> 3
        guard size > 0, pos + size <= b.count else { break }
        out.append(Array(b[pos..<(pos + size)]))
        pos += size
    }
    return out
}

/// Đồng bộ giờ quay giữa các iPhone (bản Mac của CamClock trên Android).
public enum CamSync {
    /// Giờ máy này gán cho khung − giờ quay thật. offUs = đồng hồ máy này − đồng hồ iPhone.
    public static func latencyUs(ts: UInt32, wallUs: Int64, offUs: Int64) -> Int64 {
        let phone = UInt32(truncatingIfNeeded: (wallUs - offUs) * 9 / 100)
        return Int64(Int32(bitPattern: phone &- ts)) * 100 / 9
    }
    /// Camera nhanh chờ camera chậm nhất (µs).
    public static func offsets(_ latencyUs: [Int: Int64]) -> [Int: Int64] {
        guard let m = latencyUs.values.max() else { return [:] }
        return latencyUs.mapValues { min(500_000, max(0, m - $0)) }
    }
}
