import CoreVideo
import Foundation
import Network
import VarCheckCore

/// Camera người dùng đã cài. iPhone: tên mạng (Bonjour) + địa chỉ lần cuối nối được ("192.168.1.76" hoặc "host:cổng").
/// Imou / RTSP: địa chỉ + đường dẫn; mật khẩu nằm trong Keychain, không lưu ở đây.
struct CamConfig: Codable, Equatable {
    enum Kind: String, Codable { case iphone, imou, rtsp }
    var name = ""
    var address = ""
    var kind = Kind.iphone
    /// Tên người dùng tự đặt.
    var title = ""
    /// Mã điều khiển của VAR Cam bản cũ.
    var pin = ""
    var serial = ""
    var user = "admin"
    /// Imou: dùng luồng phụ (nhẹ, kém nét).
    var sub = false
    /// RTSP bất kỳ: phần sau máy chủ, vd "/stream1".
    var path = ""
    /// 4 góc sân trên hình (0…1): gần-trái, gần-phải, xa-trái, xa-phải.
    var court = [Double]()
    /// Mã đời máy iPhone VAR Cam báo (vd "iPhone14,3"), để hiện tên "iPhone 13 Pro Max".
    var device = ""
    /// Chỗ đặt quanh sân: "0"…"7" (xem CamSpot), "" = chưa đặt.
    var spot = ""
    /// Camera đầu lưới: vùng sân (4 điểm 0…1) đủ 4 người thì lên hình.
    var zone = [Double]()
    /// Chỉ dùng cho Check VAR: vẫn ghi hình để xem lại, không bao giờ lên sóng (vd màn trập nhanh bị chớp đèn).
    var varOnly = false

    init(name: String = "", address: String = "") {
        self.name = name
        self.address = address
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        name = get(.name, name)
        address = get(.address, address)
        kind = get(.kind, kind)
        title = get(.title, title)
        pin = get(.pin, pin)
        serial = get(.serial, serial)
        user = get(.user, user)
        sub = get(.sub, sub)
        path = get(.path, path)
        court = get(.court, court)
        if court.count != 8 { court = [] }
        spot = get(.spot, spot)
        device = get(.device, device)
        zone = get(.zone, zone)
        if zone.count != 8 { zone = [] }
        varOnly = get(.varOnly, varOnly)
    }

    var isSet: Bool { !name.isEmpty || !address.isEmpty || !serial.isEmpty }
    var isIphone: Bool { kind == .iphone }
    var label: String {
        if title.isEmpty, isIphone, let m = IphoneModels.name(device) { return m }
        return [title, name, serial, address].first { !$0.isEmpty } ?? ""
    }
    /// Tên mục mật khẩu trong Keychain.
    var secretID: String { serial.isEmpty ? address : serial }
    var rtspPath: String {
        switch kind {
        case .iphone: return "/live"
        case .imou: return "/cam/realmonitor?channel=1&subtype=\(sub ? 1 : 0)"
        case .rtsp: return path.hasPrefix("/") ? path : "/" + path
        }
    }
    var port: UInt16 { isIphone ? 8554 : 554 }
    /// Đổi các mục khác (tên, vạch sân…) thì không cần nối lại.
    func sameLink(_ o: CamConfig) -> Bool {
        guard kind == o.kind, isSet == o.isSet else { return false }
        if isIphone { return name == o.name && !name.isEmpty || address == o.address && !address.isEmpty }
        return secretID == o.secretID && user == o.user && rtspPath == o.rtspPath
    }
}

/// Tìm iPhone đang mở VAR Cam: nghe tên qua Bonjour rồi lấy IP; mạng chặn Bonjour thì quét dải IP ([scan]).
final class Discovery {
    private var browser: NWBrowser?
    private let q = DispatchQueue(label: "bonjour")
    private let found = Locked([String: NWEndpoint]())
    /// Tên → IP đã hỏi được. Chỉ dùng trên [q].
    private var addresses = [String: String]()
    private var asking = Set<String>()
    private var scanned = Set<String>()
    private var scanning = false

    // Tất cả gọi trên main
    var onChange: (([String]) -> Void)?
    /// Một iPhone vừa mở VAR Cam: (tên, địa chỉ). Tên rỗng = tìm thấy bằng quét IP.
    var onSeen: ((String, String) -> Void)?
    /// iPhone ở địa chỉ này đã tắt VAR Cam / rời mạng.
    var onGone: ((String) -> Void)?
    /// macOS chưa cho app dùng Mạng cục bộ.
    var onBlocked: ((Bool) -> Void)?

    func start() {
        q.async {
            let b = NWBrowser(for: .bonjour(type: "_varcam._tcp", domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                var m = [String: NWEndpoint]()
                for r in results { if case .service(let name, _, _, _) = r.endpoint { m[name] = r.endpoint } }
                self.found.value = m
                let names = m.keys.sorted()
                DispatchQueue.main.async { self.onChange?(names) }
                for n in self.addresses.keys where m[n] == nil {
                    guard let a = self.addresses.removeValue(forKey: n), !self.addresses.values.contains(a) else { continue }
                    Log.write("tìm iPhone", "\(n) đã rời mạng")
                    DispatchQueue.main.async { self.onGone?(a) }
                }
                for n in names where self.addresses[n] == nil { self.resolve(n) }
            }
            b.stateUpdateHandler = { [weak self] st in
                guard let self else { return }
                switch st {
                case .ready: DispatchQueue.main.async { self.onBlocked?(false) }
                case .waiting(let e):
                    Log.write("tìm iPhone", "đang chờ: \(e)")
                    if case .dns(let c) = e, c == -65570 { DispatchQueue.main.async { self.onBlocked?(true) } } // PolicyDenied
                case .failed(let e):
                    Log.write("tìm iPhone", "\(e)")
                    self.browser?.cancel()
                    self.q.asyncAfter(deadline: .now() + 5) { self.start() }
                default: break
                }
            }
            self.browser = b
            b.start(queue: self.q)
        }
    }
    func endpoint(_ name: String) -> NWEndpoint? { found.value[name] }

    /// Nối thử 1 lần để biết IP của máy tên [name].
    private func resolve(_ name: String) {
        guard let e = found.value[name], asking.insert(name).inserted else { return }
        Discovery.probe(e, timeout: 4, on: q) { [weak self] a in
            guard let self else { return }
            self.asking.remove(name)
            guard self.found.value[name] != nil else { return }
            guard let a else {
                self.q.asyncAfter(deadline: .now() + 2) { self.resolve(name) }
                return
            }
            self.addresses[name] = a
            Log.write("tìm iPhone", "\(name) ở \(a)")
            DispatchQueue.main.async { self.onSeen?(name, a) }
        }
    }

    /// Quét cả dải IP của mạng đang dùng (x.x.x.1–254) tìm máy mở cổng VAR Cam.
    func scan() {
        q.async {
            guard !self.scanning, let mine = Discovery.localIPv4() else { return }
            self.scanning = true
            let net = mine.split(separator: ".").prefix(3).joined(separator: ".")
            var todo = (1...254).map { "\(net).\($0)" }
            var left = todo.count
            var hits = Set<String>()
            func end() {
                left -= 1
                if left > 0 { next(); return }
                self.scanning = false
                for a in self.scanned.subtracting(hits) where !self.addresses.values.contains(a) { DispatchQueue.main.async { self.onGone?(a) } }
                self.scanned = hits
            }
            func next() {
                guard let ip = todo.popLast() else { return }
                Discovery.probe(.hostPort(host: NWEndpoint.Host(ip), port: 8554), timeout: 0.8, on: self.q) { a in
                    guard a != nil else { end(); return }
                    // Cổng 8554 có thể là camera khác: hỏi thêm cổng điều khiển của VAR Cam
                    VarCamHTTP.call(ip, "GET", "/ping", [:], timeout: 2) { code, j in
                        self.q.async {
                            if code == 200, j["ok"] as? Bool == true {
                                hits.insert(ip)
                                if !self.scanned.contains(ip) { Log.write("tìm iPhone", "quét IP thấy \(ip)") }
                                DispatchQueue.main.async { self.onSeen?("", ip) }
                            }
                            end()
                        }
                    }
                }
            }
            for _ in 0..<32 { next() }
        }
    }

    /// Nối TCP thử; trả "ip" (cổng 8554) hoặc "ip:cổng", nil nếu không nối được.
    private static func probe(_ e: NWEndpoint, timeout: Double, on q: DispatchQueue, _ done: @escaping (String?) -> Void) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: e, using: params)
        var finished = false
        func finish(_ a: String?) {
            if finished { return }
            finished = true
            c.cancel()
            done(a)
        }
        c.stateUpdateHandler = { st in
            switch st {
            case .ready:
                guard case .hostPort(let h, let p)? = c.currentPath?.remoteEndpoint else { finish(nil); return }
                let host = "\(h)".components(separatedBy: "%").first ?? ""
                finish(p.rawValue == 8554 ? host : "\(host):\(p.rawValue)")
            case .failed, .waiting: finish(nil)
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }

    /// IP của máy Mac trong mạng nội bộ (Wi-Fi / dây).
    static func localIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p?.pointee {
            p = i.ifa_next
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name).hasPrefix("en") else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: buf)
            let o = ip.split(separator: ".").compactMap { Int($0) }
            if o.count == 4, o[0] == 192 && o[1] == 168 || o[0] == 10 || o[0] == 172 && (16...31).contains(o[1]) { return ip }
        }
        return nil
    }
}

/// 1 camera: nối RTSP, tự nối lại, ghi vòng, giải mã, giữ hàng đợi khung cho PROGRAM.
final class Camera {
    struct Stats {
        var state = "Chưa cài camera"
        var live = false
        var fps = 0
        var width = 0
        var height = 0
        var mbps = 0.0
        var latencyMs: Int?
        var reconnects = 0
        var decodeErrors = 0
        var bufferedS = 0
        var recordError: String?
        /// Đã thôi tự dò (camera tắt lâu): chờ người dùng bấm "Dò lại".
        var waiting = false
        /// Đang dò theo lệnh người dùng.
        var searching = false
    }

    let index: Int
    let recorder: RingRecorder
    private let discovery: Discovery
    private let q: DispatchQueue
    private let frames = Locked(FrameQueue<CVPixelBuffer>(cap: 75))
    private let shared = Locked(Stats())
    /// Bù đồng bộ: khung của camera này hiện chậm thêm chừng này (µs).
    let syncUs = Locked<Int64>(0)
    /// Tiếng: gói AAC + giờ. Gọi trên luồng của camera.
    let onAudio = Locked<(([UInt8], Int64) -> Void)?>(nil)
    private let setUp = Locked(false)
    var isSet: Bool { setUp.value }
    /// IP đang nối (để gửi lệnh tới VAR Cam).
    let hostNow = Locked("")
    let audioFormat = Locked<SDPInfo.Audio?>(nil)
    /// Đã nối được vào địa chỉ này → lưu lại cho lần sau. Gọi trên main.
    var onAddress: ((Int, String) -> Void)?
    /// VAR Cam báo đời máy (mã như "iPhone14,3"). Gọi trên main.
    var onModel: ((Int, String) -> Void)?
    private var modelAsked = ""

    private let decoder: H264Decoder

    // Chỉ dùng trên [q]
    private var config = CamConfig()
    private var conn: NWConnection?
    private var gen = 0
    private var attempts = 0
    /// Đang dò theo nút "Dò lại".
    private var manual = false
    /// Tự nối lại chừng này lần rồi thôi (giống Tab 3.78); bấm "Dò lại" được [manualTries] lần.
    private static let autoTries = 4, manualTries = 2
    private var auth: RTSPAuth?
    private var asked = false
    private var finding = false
    private var demux = RTSPDemuxer()
    private var video = H264Assembler()
    private var audioClock = ClockEnvelope(rate: 48_000)
    private var sdp: SDPInfo?
    private var base = ""
    private var cseq = 0
    private var session = ""
    private var waiting: ((RTSPResponse) -> Void)?
    private var format: VideoFormat?
    private var lastData: Int64 = 0
    private var lastFrame: Int64 = 0
    private var lastPing: Int64 = 0
    private var playing = false
    /// Đang chỉ giải mã khung gốc (camera Chỉ Check VAR).
    private var keyOnly = false
    private var count = 0
    private var bytes = 0
    private var tickAt: Int64 = 0
    private var timer: DispatchSourceTimer?
    // Đồng bộ giờ với iPhone
    private var host = ""
    private var clockOff: Int64? { didSet { clockShared.value = clockOff } }
    /// Giờ máy này − giờ iPhone (µs), đọc được từ mọi luồng (VAR iPhone dùng).
    let clockShared = Locked<Int64?>(nil)
    private var clockAt: Int64 = .min
    private var latency: Double?
    private var asking = false

    init(index: Int, discovery: Discovery, dir: URL) {
        self.index = index
        self.discovery = discovery
        decoder = H264Decoder(sync: false) { [frames] pb, t in frames.with { $0.push(pb, at: t) } }
        recorder = RingRecorder(name: "cam\(index + 1)", dir: dir, keepUs: 330_000_000)
        q = DispatchQueue(label: "cam\(index + 1)", qos: .userInteractive)
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    var stats: Stats {
        var s = shared.value
        s.bufferedS = Int(recorder.bufferedUs / 1_000_000)
        s.recordError = recorder.error
        s.decodeErrors = decoder.errorCount
        return s
    }
    var latencyUs: Int64? { shared.value.latencyMs.map { Int64($0) * 1000 } }

    func pick(_ target: Int64) -> CVPixelBuffer? {
        let t = target - syncUs.value
        return frames.with { $0.pick(t)?.v }
    }
    func takeLate() -> Int { frames.with { $0.takeLate() } }

    func set(_ c: CamConfig) {
        q.async {
            guard c != self.config else { return }
            // Cùng tên, hoặc cùng IP mà iOS đổi tên ("iPhone (2)") → vẫn là máy đó, giữ kết nối
            let sameDevice = self.conn != nil && c.sameLink(self.config)
            self.config = c
            self.setUp.value = c.isSet
            if sameDevice { return } // chỉ cập nhật địa chỉ vừa nối được
            self.attempts = 0
            self.manual = false
            self.drop(c.isSet ? "Đang nối…" : "Chưa cài camera", retry: 0)
            self.frames.with { $0.clear() }
        }
    }

    /// iPhone vừa hiện lại trong mạng: nối ngay, không chờ hết giờ nghỉ.
    func retryNow() {
        q.async {
            guard self.config.isSet, !self.playing else { return }
            self.attempts = 0
            self.manual = false
            self.drop("Đang nối…", retry: 0)
        }
    }

    /// Nút "Dò lại": dò thêm vài lần rồi lại thôi.
    func searchAgain() {
        q.async {
            guard self.config.isSet, !self.playing else { return }
            self.attempts = 0
            self.manual = true
            self.drop("Đang dò…", retry: 0)
        }
    }

    // MARK: - Nối

    private static func explain(_ e: NWError, _ iphone: Bool) -> String {
        switch e {
        case .posix(.ECONNREFUSED): return iphone ? "Chờ VAR Cam — mở app trên iPhone là có hình lại" : "Camera từ chối kết nối — kiểm tra IP và cổng"
        case .posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN), .posix(.ENETUNREACH), .posix(.ENETDOWN):
            return "Không thấy \(iphone ? "iPhone" : "camera") trong mạng — kiểm tra Wi-Fi"
        default: return "Mất kết nối (\(e.localizedDescription))"
        }
    }

    private func connect() {
        guard config.isSet, conn == nil else { return }
        if !config.isIphone, !config.serial.isEmpty, config.address.isEmpty || attempts % 4 == 3 {
            findImou()
            if config.address.isEmpty { return }
        }
        let service = config.name.isEmpty || !config.isIphone ? nil : discovery.endpoint(config.name)
        // Thử địa chỉ đã nhớ trước, hỏng thì xen kẽ với tìm theo tên (router đổi IP)
        // (ít khi theo tên: 2 máy trùng tên thì tên có thể trỏ sang máy kia)
        let byAddress = !config.address.isEmpty && (service == nil || attempts % 4 != 3)
        let target: NWEndpoint
        if byAddress {
            let p = config.address.split(separator: ":")
            let port = p.count == 2 ? UInt16(p[1]) ?? config.port : config.port
            target = .hostPort(host: NWEndpoint.Host(String(p.first ?? "")), port: NWEndpoint.Port(rawValue: port) ?? 554)
        } else if let service {
            target = service
        } else {
            attempts += 1
            drop("Không thấy \(config.name) trong mạng", retry: 2)
            return
        }
        attempts += 1
        gen += 1
        let g = gen
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        let params = NWParameters(tls: nil, tcp: tcp)
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: target, using: params)
        conn = c
        demux = RTSPDemuxer()
        video = H264Assembler()
        waiting = nil
        session = ""
        auth = nil
        asked = false
        playing = false
        lastData = nowUs()
        c.stateUpdateHandler = { [weak self] st in
            guard let self, self.gen == g else { return }
            switch st {
            case .ready: self.opened(c)
            case .failed(let e), .waiting(let e): self.drop(Camera.explain(e, self.config.isIphone), retry: self.backoff)
            default: break
            }
        }
        c.start(queue: q)
    }

    private var backoff: Double { attempts < 8 ? 1 : 5 }

    private func opened(_ c: NWConnection) {
        var port: UInt16 = 8554
        if case .hostPort(let h, let p)? = c.currentPath?.remoteEndpoint {
            host = "\(h)".components(separatedBy: "%").first ?? ""
            port = p.rawValue
        }
        hostNow.value = host
        read(c, gen)
        describe(port)
    }

    /// Tìm lại IP của camera Imou theo số serial (router hay đổi IP).
    private func findImou() {
        guard !finding else { return }
        finding = true
        let serial = config.serial
        shared.with { $0.state = "Đang tìm camera \(serial)…" }
        ImouDiscovery.search(hint: config.address) { [weak self] found in
            guard let self else { return }
            self.q.async {
                self.finding = false
                guard self.config.serial == serial, self.conn == nil || !self.playing else { return }
                if let d = found.first(where: { $0.serial.caseInsensitiveCompare(serial) == .orderedSame }) {
                    guard d.ip != self.config.address else { return }
                    self.config.address = d.ip
                    DispatchQueue.main.async { self.onAddress?(self.index, d.ip) }
                    self.drop("Đang nối…", retry: 0)
                } else if self.config.address.isEmpty {
                    self.attempts += 1
                    self.drop("Không thấy camera \(serial) trong mạng", retry: 5)
                }
            }
        }
    }

    private func describe(_ port: UInt16) {
        let url = "rtsp://\(host):\(port)\(config.rtspPath)"
        request("DESCRIBE", url, ["Accept: application/sdp"]) { [weak self] r in
            guard let self else { return }
            if r.status == 401, !self.asked, let a = RTSPAuth(r.headers["www-authenticate"] ?? "") {
                self.asked = true
                self.auth = a
                self.describe(port)
                return
            }
            guard r.status == 200, let i = SDPInfo(r.body) else {
                let why = r.status == 401 ? "Sai mật khẩu / mã an toàn của camera" : r.status == 200 ? "Camera gửi kiểu hình chưa hỗ trợ"
                    : r.status == 503 ? "iPhone chưa có hình" : "Camera trả lỗi \(r.status)"
                self.drop(why, retry: r.status == 401 ? 15 : 2) // sai mã mà thử dồn dập thì Imou khoá tài khoản
                return
            }
            self.sdp = i
            self.video = H264Assembler(hevc: i.hevc)
            self.base = r.headers["content-base"] ?? url + "/"
            if let s = i.sps, let p = i.pps, !i.hevc || i.vps != nil { self.useFormat(i.vps ?? [], s, p) }
            self.audioClock = ClockEnvelope(rate: i.audio?.rate ?? 48_000)
            self.audioFormat.value = i.audio
            self.setup(i)
            let addr = port == self.config.port ? self.host : "\(self.host):\(port)"
            DispatchQueue.main.async { self.onAddress?(self.index, addr) }
        }
    }

    private func setup(_ i: SDPInfo) {
        request("SETUP", url(i.videoControl), ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"]) { [weak self] r in
            guard let self else { return }
            guard r.status == 200 else { self.drop("Camera từ chối hình (\(r.status))", retry: 2); return }
            self.session = r.headers["session"]?.components(separatedBy: ";").first ?? ""
            guard let a = i.audio else { self.play(); return }
            self.request("SETUP", self.url(a.control), ["Transport: RTP/AVP/TCP;unicast;interleaved=2-3"]) { [weak self] _ in
                self?.play()
            }
        }
    }

    private func play() {
        request("PLAY", base, ["Range: npt=0.000-"]) { [weak self] r in
            guard let self else { return }
            guard r.status == 200 else { self.drop("Camera từ chối phát (\(r.status))", retry: 2); return }
            self.playing = true
            self.lastFrame = nowUs()
        }
    }

    private func url(_ control: String) -> String {
        control.hasPrefix("rtsp://") ? control : base + (base.hasSuffix("/") ? "" : "/") + control
    }

    private func request(_ method: String, _ url: String, _ extra: [String], _ done: ((RTSPResponse) -> Void)?) {
        cseq += 1
        var s = "\(method) \(url) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: VarCheck\r\n"
        if !session.isEmpty { s += "Session: \(session)\r\n" }
        if var a = auth {
            s += a.header(method: method, uri: url, user: config.user, password: CamSecret.load(config.secretID)) + "\r\n"
            auth = a
        }
        for e in extra { s += e + "\r\n" }
        if let done { waiting = done }
        conn?.send(content: Data((s + "\r\n").utf8), completion: .contentProcessed { _ in })
    }

    private func read(_ c: NWConnection, _ g: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self, self.gen == g else { return }
            if let data, !data.isEmpty { self.received([UInt8](data)) }
            guard self.gen == g else { return }
            if done || error != nil {
                self.drop(self.config.isIphone ? "iPhone ngắt kết nối" : "Camera ngắt kết nối", retry: self.backoff)
            } else {
                self.read(c, g)
            }
        }
    }

    private func received(_ b: [UInt8]) {
        let at = nowUs()
        lastData = at
        bytes += b.count
        let g = gen
        do {
            for e in try demux.feed(b) {
                guard gen == g else { return }
                switch e {
                case .response(let r):
                    let w = waiting
                    waiting = nil
                    w?(r)
                case .packet(let ch, let d):
                    guard let p = RTPPacket(d) else { continue }
                    if ch == 0 {
                        for au in video.push(p, arrivalUs: at) { frame(au) }
                    } else if ch == 2 {
                        let t = audioClock.wallUs(ts: p.ts, arrivalUs: at)
                        guard let out = onAudio.value, let rate = sdp?.audio?.rate else { continue }
                        for (i, u) in aacUnits(p.payload).enumerated() { out(u, t + Int64(i) * 1_024_000_000 / Int64(rate)) }
                    }
                }
            }
        } catch {
            drop("\(error)", retry: 1)
        }
    }

    private func useFormat(_ vps: [UInt8], _ sps: [UInt8], _ pps: [UInt8]) {
        if let f = format, f.vps == vps, f.sps == sps, f.pps == pps { return }
        guard let f = VideoFormat(vps: vps, sps: sps, pps: pps) else { return }
        format = f
        Log.write("cam\(index + 1)", "hình \(f.width)x\(f.height)")
        shared.with { $0.width = f.width; $0.height = f.height }
    }

    private func frame(_ au: AccessUnit) {
        if au.hevc {
            if let v = au.parameterSet(32), let s = au.parameterSet(33), let p = au.parameterSet(34) { useFormat(v, s, p) }
        } else if let s = au.parameterSet(7), let p = au.parameterSet(8) { useFormat([], s, p) }
        let data = au.avcc
        guard let f = format, !data.isEmpty else { return }
        lastFrame = nowUs()
        count += 1
        attempts = 0
        recorder.append(data, format: f, key: au.key, wallUs: au.wallUs)
        // Camera "Chỉ Check VAR": vẫn ghi đủ mọi khung cho VAR, nhưng chỉ giải mã khung gốc (~1 ảnh/giây) cho ô nhỏ
        // → iPad đỡ tốn bộ giải mã. Thôi "Chỉ Check VAR" thì chờ khung gốc kế tiếp rồi giải mã lại đủ.
        if config.varOnly {
            keyOnly = true
            if au.key { decoder.decode(data, format: f, key: au.key, timeUs: au.wallUs) }
        } else if !keyOnly || au.key {
            keyOnly = false
            decoder.decode(data, format: f, key: au.key, timeUs: au.wallUs)
        }
        if let off = clockOff, au.key {
            let l = CamSync.latencyUs(ts: au.ts, wallUs: au.wallUs, offUs: off)
            if l > -20_000 && l < 1_500_000 {
                latency = latency.map { $0 + (Double(l) - $0) * 0.2 } ?? Double(l)
            } else {
                // Đồng hồ iPhone về 0 (máy khởi động lại) → đo lại
                latency = nil
                clockOff = nil
                clockAt = .min
            }
        }
    }

    private func drop(_ why: String, retry: Double) {
        let had = playing
        if playing {
            Log.write("cam\(index + 1)", why)
            shared.with { $0.reconnects += 1 }
        }
        gen += 1
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        playing = false
        waiting = nil
        shared.with { $0.state = why; $0.live = false; $0.fps = 0 }
        let g = gen
        // Camera tắt: thử vài lần rồi thôi, không dò mãi. Đang nhận hình mà rớt thì [attempts] = 0 nên luôn được nối lại
        let stop = config.isSet && !had && retry > 0 && attempts >= (manual ? Self.manualTries : Self.autoTries)
        if stop { manual = false }
        let m = manual
        shared.with { $0.waiting = stop; $0.searching = m }
        if config.isSet, !stop {
            q.asyncAfter(deadline: .now() + retry) { [weak self] in
                guard let self, self.gen == g else { return }
                self.connect()
            }
        }
    }

    // MARK: - Mỗi giây

    private func tick() {
        let now = nowUs()
        let dt = max(0.5, Double(now - tickAt) / 1_000_000)
        tickAt = now
        let lat = playing ? latency.map { Int($0 / 1000) } : nil // camera đã tắt thì các camera khác khỏi chờ
        let (n, b) = (count, bytes)
        count = 0
        bytes = 0
        shared.with {
            $0.fps = Int((Double(n) / dt).rounded())
            $0.mbps = Double(b) * 8 / dt / 1_000_000
            $0.latencyMs = lat
            if n > 0 { $0.live = true; $0.state = "Đang nhận hình"; $0.waiting = false; $0.searching = false }
        }
        guard conn != nil else { return }
        if playing ? now - lastFrame > 4_000_000 : now - lastData > 8_000_000 {
            drop("Không nhận được hình", retry: 0.2)
            return
        }
        if playing, now - lastPing > 25_000_000 {
            lastPing = now
            request("OPTIONS", base, [], nil)
        }
        // Hỏi giờ iPhone: mỗi 10 phút, chưa được thì thử lại sau 30 s
        let wait: Int64 = clockOff == nil ? 30_000_000 : 600_000_000
        if playing, config.isIphone, !asking, !host.isEmpty, clockAt == .min || now - clockAt > wait {
            asking = true
            clockAt = now
            measureClock(host, left: 8, best: nil)
        }
        // Hỏi đời iPhone 1 lần cho mỗi địa chỉ (VAR Cam mới trả "model" ở /ping)
        if playing, config.isIphone, config.device.isEmpty, !host.isEmpty, modelAsked != host {
            modelAsked = host
            let i = index
            VarCamHTTP.call(host, "GET", "/ping", [:], timeout: 2) { [weak self] code, j in
                guard code == 200, let m = j["model"] as? String, !m.isEmpty else { return }
                DispatchQueue.main.async { self?.onModel?(i, m) }
            }
        }
    }

    /// Hỏi giờ iPhone vài lần, lấy lần trả lời nhanh nhất.
    private func measureClock(_ h: String, left: Int, best: (rtt: Int64, off: Int64)?) {
        let t0 = nowUs()
        VarCamHTTP.call(h, "POST", "/vision", ["after": 2_000_000_000], pin: config.pin, timeout: 1) { [weak self] code, json in
            let t1 = nowUs()
            guard let self else { return }
            self.q.async {
                var b = best
                if code == 200, json["pts"] as? String == "host", let ms = (json["now"] as? NSNumber)?.doubleValue {
                    if b == nil || t1 - t0 < b!.rtt { b = (t1 - t0, (t0 + t1) / 2 - Int64(ms * 1000)) }
                } else if best == nil {
                    self.asking = false
                    Log.write("cam\(self.index + 1)", "không đo được giờ iPhone (mã \(code)) → canh theo giờ hình tới")
                    return
                }
                if left > 1, h == self.host {
                    self.measureClock(h, left: left - 1, best: b)
                } else {
                    self.asking = false
                    if let b, b.rtt < 150_000, h == self.host { self.clockOff = b.off }
                }
            }
        }
    }
}

/// Hỏi/đáp HTTP + JSON với app VAR Cam (cổng 8555).
enum VarCamHTTP {
    private static let q = DispatchQueue(label: "varcam.http")

    static func call(_ host: String, _ method: String, _ path: String, _ body: [String: Any], pin: String = "", timeout: Double,
                     _ done: @escaping (Int, [String: Any]) -> Void) {
        let c = NWConnection(host: NWEndpoint.Host(host), port: 8555, using: .tcp)
        let payload = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\n"
        if !pin.isEmpty { head += "X-VarCam-Pin: \(pin)\r\n" }
        head += "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        var finished = false // chỉ đụng tới trên [q]
        func finish(_ data: Data) {
            if finished { return }
            finished = true
            c.cancel()
            guard let r = data.range(of: Data("\r\n\r\n".utf8)) else { done(-1, [:]); return }
            let first = String(decoding: data[..<r.lowerBound], as: UTF8.self).split(separator: " ")
            let code = first.count > 1 ? Int(first[1]) ?? -1 : -1
            let obj = try? JSONSerialization.jsonObject(with: Data(data[r.upperBound...]))
            done(code, obj as? [String: Any] ?? [:])
        }
        func read(_ sofar: Data) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, end, err in
                var all = sofar
                if let d { all.append(d) }
                if end || err != nil || all.count > 1_000_000 { finish(all) } else { read(all) }
            }
        }
        c.stateUpdateHandler = { st in
            switch st {
            case .ready:
                c.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in })
                read(Data())
            case .failed, .waiting: finish(Data())
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + timeout) { finish(Data()) }
    }
}
