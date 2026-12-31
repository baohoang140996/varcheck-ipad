import Foundation
import Security

/// Mật khẩu / mã an toàn của camera Imou, RTSP: chỉ nằm trong Keychain.
enum CamSecret {
    private static func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.varcheck.mac.camera", kSecAttrAccount: id]
    }
    static func load(_ id: String) -> String {
        guard !id.isEmpty else { return "" }
        var q = query(id)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    static func save(_ id: String, _ secret: String) {
        guard !id.isEmpty else { return }
        SecItemDelete(query(id) as CFDictionary)
        guard !secret.isEmpty else { return }
        var q = query(id)
        q[kSecValueData] = Data(secret.utf8)
        let r = SecItemAdd(q as CFDictionary, nil)
        if r != errSecSuccess { Log.write("camera", "không lưu được mật khẩu vào Keychain (\(r))") }
    }
}

/// Tìm camera Imou/Dahua trong mạng (giao thức DHIP, UDP 37810) như bản Android.
enum ImouDiscovery {
    struct Device: Identifiable, Equatable {
        let serial: String
        let ip: String
        let model: String
        var id: String { serial }
    }

    private static let packet: [UInt8] = {
        let body = [UInt8](#"{"method":"DHDiscover.search","params":{"mac":"","uni":1}}"#.utf8)
        func le(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
        return le(0x20) + [UInt8]("DHIP".utf8) + le(0) + le(0) + le(body.count) + le(0) + le(body.count) + le(0) + body
    }()

    /// Trả kết quả trên luồng nền sau ~3 giây.
    static func search(hint: String = "", _ done: @escaping ([Device]) -> Void) {
        DispatchQueue.global(qos: .utility).async { done(run(hint)) }
    }

    private static func run(_ hint: String) -> [Device] {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { return [] }
        defer { close(s) }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        func send(_ ip: String) {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = UInt16(37_810).bigEndian
            guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return }
            withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(s, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        let hintIP = hint.components(separatedBy: ":")[0]
        for ip in [hintIP, "239.255.255.251", "255.255.255.255"] { send(ip) }
        var nets = Set<String>()
        for ip in [hintIP, Discovery.localIPv4() ?? ""] {
            let o = ip.split(separator: ".")
            if o.count == 4 { nets.insert(o.prefix(3).joined(separator: ".")) }
        }
        for n in nets { for i in 1...255 { send("\(n).\(i)") } }
        var found = [String: Device]()
        let end = Date().addingTimeInterval(3)
        var buf = [UInt8](repeating: 0, count: 65_535)
        while Date() < end {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 32 else { continue }
            let ip = String(cString: inet_ntoa(from.sin_addr))
            if let d = parse(Array(buf[32..<n]), ip) { found[d.serial] = d }
        }
        return found.values.sorted { $0.serial < $1.serial }
    }

    static func parse(_ b: [UInt8], _ from: String) -> Device? {
        guard let a = b.firstIndex(of: UInt8(ascii: "{")), let e = b.lastIndex(of: UInt8(ascii: "}")), a < e,
              let j = try? JSONSerialization.jsonObject(with: Data(b[a...e])) as? [String: Any],
              let info = (j["params"] as? [String: Any])?["deviceInfo"] as? [String: Any],
              let serial = (info["SerialNo"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty else { return nil }
        let ip = (info["IPv4Address"] as? [String: Any])?["IPAddress"] as? String ?? ""
        let model = [info["DeviceClass"], info["MachineName"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
        return Device(serial: serial, ip: ip.isEmpty ? from : ip, model: model)
    }
}
