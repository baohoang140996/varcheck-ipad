import Combine
import SwiftUI
import UIKit
import VarCheckCore

let APP_VERSION = "0.1"

/// Cài đặt của app iPad (lưu trong máy). Thiếu trường (bản cũ) thì lấy mặc định.
struct PadSettings: Codable {
    var cams = [CamConfig](repeating: CamConfig(), count: Engine.cameraCount)
    var score = ScoreState()
    var title = ""
    var showScore = true
    var showClock = true
    var destination = Destination.youtube
    var customServer = ""
    var mbps = 8
    var varSeconds = 60
    var varSpeed = 0.5
    /// Phần ô lớn so với hàng camera (thanh kéo giữa).
    var split = 0.70
    /// Bề ngang cột phải / bề ngang màn.
    var rightFrac = 0.225
    /// Chiều cao thước thời gian VAR / chiều cao màn.
    var timelineFrac = 0.245
    var scoreOpen = true
    var hideCams = false

    init() {}

    enum CodingKeys: String, CodingKey {
        case cams, score, title, showScore, showClock, destination, customServer, mbps, varSeconds, varSpeed, split, rightFrac, timelineFrac, scoreOpen, hideCams
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        cams = get(.cams, cams)
        while cams.count < Engine.cameraCount { cams.append(CamConfig()) }
        score = get(.score, score)
        title = get(.title, title)
        showScore = get(.showScore, showScore)
        showClock = get(.showClock, showClock)
        destination = get(.destination, destination)
        customServer = get(.customServer, customServer)
        mbps = get(.mbps, mbps)
        varSeconds = get(.varSeconds, varSeconds)
        varSpeed = get(.varSpeed, varSpeed)
        split = get(.split, split)
        rightFrac = get(.rightFrac, rightFrac)
        timelineFrac = get(.timelineFrac, timelineFrac)
        scoreOpen = get(.scoreOpen, scoreOpen)
        hideCams = get(.hideCams, hideCams)
    }
}

/// 1 iPhone thấy trong mạng (Bonjour hoặc quét IP).
struct Nearby: Identifiable, Equatable {
    var name: String
    var address: String
    var id: String { address }
    var label: String { name.isEmpty ? address : "\(name) · \(address)" }
}

/// Cầu nối giao diện ↔ [Engine]. Mọi thứ ở đây chạy trên main.
@MainActor
final class PadModel: ObservableObject {
    let engine = Engine()
    let programView = VideoView()
    let tileViews = (0..<Engine.cameraCount).map { _ in VideoView() }

    @Published var settings = PadSettings() { didSet { save() } }
    @Published var streamKey = ""
    @Published private(set) var active = 0
    @Published private(set) var camStats = [Camera.Stats](repeating: Camera.Stats(), count: Engine.cameraCount)
    @Published private(set) var program = Engine.Stats()
    @Published private(set) var live: LiveSession.Stats?
    @Published private(set) var replay: Replay?
    @Published private(set) var snaps = [Int: CGImage]()
    @Published private(set) var frozen = [Int: Engine.Frozen]()
    /// iPhone đang mở VAR Cam trong mạng (chưa thêm vào camera).
    @Published private(set) var nearby = [Nearby]()
    @Published private(set) var searching = false
    @Published private(set) var blocked = false
    @Published var message: String?
    @Published private(set) var toast: String?
    @Published var showAdd = false
    @Published var progFull = false
    /// Các lần bấm ĐÁNH DẤU (đồng hồ nội bộ, µs).
    @Published private(set) var marks = [Int64]()
    /// Giờ thật − đồng hồ nội bộ (µs), chốt lúc mở VAR.
    private(set) var clockOffsetUs: Int64 = 0

    private var undo = [ScoreState]()
    private var timer: Timer?
    private var ready = false
    private var toastN = 0
    private var boardSecond = 0
    private var everLive = Set<Int>()
    private var bonjour = [String]()

    var isLive: Bool { live != nil }
    var canUndo: Bool { !undo.isEmpty }
    /// Mới ghi được bao lâu (giây) — camera ghi lâu nhất.
    var recorded: Int { camStats.map { $0.bufferedS }.max() ?? 0 }
    /// Các camera đã cài, theo thứ tự ô.
    var setCams: [Int] { settings.cams.indices.filter { settings.cams[$0].isSet } }

    func start() {
        guard !ready else { return }
        if let d = UserDefaults.standard.data(forKey: "settings"), let s = try? JSONDecoder().decode(PadSettings.self, from: d) { settings = s }
        ready = true
        streamKey = KeyStore.load(settings.destination)
        engine.discovery.onChange = { [weak self] names in self?.bonjour = names }
        engine.discovery.onSeen = { [weak self] n, a in self?.seen(n, a) }
        engine.discovery.onGone = { [weak self] a in self?.nearby.removeAll { $0.address == a } }
        engine.discovery.onBlocked = { [weak self] b in self?.blocked = b }
        for (i, c) in engine.cameras.enumerated() {
            c.onAddress = { [weak self] i, a in
                guard let self, self.settings.cams[i].isSet, self.settings.cams[i].address != a else { return }
                self.settings.cams[i].address = a
                self.engine.cameras[i].set(self.settings.cams[i])
            }
            c.onModel = { [weak self] i, m in
                guard let self, self.settings.cams[i].isSet, self.settings.cams[i].device != m else { return }
                self.settings.cams[i].device = m
            }
            c.set(settings.cams[i])
        }
        for (i, v) in tileViews.enumerated() {
            v.onClick = { [weak self] in self?.cut(i) }
        }
        programView.zoomable = true
        programView.onTap = { [weak self] p, hold in
            guard let self else { return }
            self.focus(self.active, p, lock: hold)
        }
        engine.setOutput(spec)
        engine.attach(program: programView.sink, tiles: tileViews.map { $0.sink })
        refreshScore()
        engine.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        Log.write("app", "VarCheck iPad \(APP_VERSION) mở, \(setCams.count) camera")
        // Lúc mới mở: quét cả mạng 1 lần để thấy iPhone khi Bonjour không qua được (dây LAN / Wi-Fi khác dải)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.engine.discovery.scan() }
    }

    private func save() {
        guard ready, let d = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(d, forKey: "settings")
    }

    func say(_ t: String) {
        toast = t
        toastN += 1
        let n = toastN
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.toastN == n { self?.toast = nil }
        }
    }

    private func poll() {
        camStats = engine.cameras.map { $0.stats }
        program = engine.stats
        live = engine.liveStats
        // Camera đầu tiên có hình thì lên sóng luôn, nếu ô đang chọn chưa từng có hình
        for i in camStats.indices where camStats[i].live && everLive.insert(i).inserted && !isLive && !everLive.contains(active) && !settings.cams[i].varOnly { cut(i) }
        if settings.cams.indices.contains(active), settings.cams[active].varOnly,
           let o = camStats.indices.first(where: { camStats[$0].live && settings.cams[$0].isSet && !settings.cams[$0].varOnly }) { cut(o) }
        if rebuildLater, let r = replay, !r.playing { rebuildLater = false; rebuildKeep() }
        let sec = Int(Date().timeIntervalSince1970)
        if sec != boardSecond, settings.showClock || !settings.showScore { refreshScore() }
        boardSecond = sec
    }

    // MARK: Tìm iPhone

    /// iPhone vừa mở VAR Cam: máy đã cài thì nối lại, máy mới thì đưa vào danh sách của hộp Thêm camera.
    private func seen(_ name: String, _ address: String) {
        let cams = settings.cams
        let byName: Int? = name.isEmpty ? nil : cams.indices.first { cams[$0].isSet && cams[$0].name == name && !engine.cameras[$0].stats.live }
        if let i = cams.firstIndex(where: { $0.isIphone && $0.address == address }) ?? byName {
            var c = cams[i]
            if !name.isEmpty { c.name = name }
            c.address = address
            if c != cams[i] { settings.cams[i] = c; engine.cameras[i].set(c) }
            if !engine.cameras[i].stats.live { engine.cameras[i].retryNow() }
            nearby.removeAll { $0.address == address }
            return
        }
        if let k = nearby.firstIndex(where: { $0.address == address }) {
            if !name.isEmpty { nearby[k].name = name }
        } else {
            nearby.append(Nearby(name: name, address: address))
            // Quét IP không biết tên máy: hỏi VAR Cam
            if name.isEmpty {
                VarCamHTTP.call(address, "GET", "/status", [:], timeout: 3) { [weak self] code, j in
                    guard code == 200, let n = j["name"] as? String, !n.isEmpty else { return }
                    DispatchQueue.main.async {
                        guard let self, let k = self.nearby.firstIndex(where: { $0.address == address }) else { return }
                        self.nearby[k].name = n
                    }
                }
            }
        }
    }

    /// Nút Tìm lại: quét cả mạng (Bonjour vẫn chạy song song).
    func searchNow() {
        searching = true
        engine.discovery.scan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.searching = false }
    }

    // MARK: Camera

    var emptySlot: Int? { settings.cams.firstIndex { !$0.isSet } }

    static func validIP(_ s: String) -> Bool {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    /// Thêm camera từ hộp Thêm camera. Trả lời báo lỗi (nil = được).
    func addCamera(name: String, address: String, varOnly: Bool, main: Bool) -> String? {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard Self.validIP(a) else { return "Địa chỉ IP chưa đúng (ví dụ 192.168.1.92)" }
        if let i = settings.cams.firstIndex(where: { $0.isSet && $0.address == a }) { return "iPhone này đã có ở \(camName(i))" }
        guard let i = emptySlot else { return "Đã dùng hết \(Engine.cameraCount) ô camera" }
        var c = CamConfig(name: name.trimmingCharacters(in: .whitespaces), address: a)
        c.varOnly = varOnly
        if main, i != 0 {
            // Camera chính: lên ô đầu, các ô khác lùi lại
            var cams = settings.cams.filter { $0.isSet }
            cams.insert(c, at: 0)
            while cams.count < Engine.cameraCount { cams.append(CamConfig()) }
            settings.cams = cams
            for (k, cc) in cams.enumerated() { engine.cameras[k].set(cc) }
            active = 0
        } else {
            settings.cams[i] = c
            engine.cameras[i].set(c)
        }
        nearby.removeAll { $0.address == a }
        Log.write("camera", "thêm \(c.label) \(varOnly ? "(chỉ Check VAR)" : "")")
        say("Đã thêm \(c.label)")
        return nil
    }

    func removeCamera(_ i: Int) {
        let c = settings.cams[i]
        settings.cams[i] = CamConfig()
        engine.cameras[i].set(settings.cams[i])
        Log.write("camera", "bỏ \(c.label)")
        if active == i, let o = setCams.first(where: { camStats[$0].live && !settings.cams[$0].varOnly }) { cut(o) }
    }

    func camName(_ i: Int) -> String {
        guard settings.cams.indices.contains(i), settings.cams[i].isSet else { return "Camera \(i + 1)" }
        return settings.cams[i].label
    }

    func cut(_ i: Int) {
        guard engine.cameras.indices.contains(i), settings.cams[i].isSet, !settings.cams[i].varOnly else { return }
        guard engine.cameras[i].stats.live else {
            if i != active { say("\(camName(i)) chưa có hình — chưa lên sóng được") }
            return
        }
        active = i
        engine.cut(to: i)
    }

    func setVarOnly(_ i: Int, _ on: Bool) {
        settings.cams[i].varOnly = on
        if on, active == i, let o = setCams.first(where: { $0 != i && !settings.cams[$0].varOnly && camStats[$0].live }) { cut(o) }
    }

    func setPin(_ i: Int, _ pin: String) {
        settings.cams[i].pin = pin
        engine.cameras[i].set(settings.cams[i])
    }

    func retry(_ i: Int) { engine.cameras[i].searchAgain() }

    /// Lấy nét + đo sáng ở 1 điểm của hình (0…1); [lock] = khoá nét & sáng.
    func focus(_ i: Int, _ p: CGPoint, lock: Bool) {
        guard settings.cams.indices.contains(i), settings.cams[i].isIphone, engine.cameras[i].stats.live else { return }
        let h = engine.cameras[i].hostNow.value
        VarCamHTTP.call(h, "POST", "/action", ["action": lock ? "focusLock" : "focus", "x": Double(p.x), "y": Double(p.y)],
                        pin: settings.cams[i].pin, timeout: 3) { [weak self] code, _ in
            DispatchQueue.main.async {
                self?.say(code == 200 ? (lock ? "Đã khoá nét & sáng" : "Lấy nét \(self?.camName(i) ?? "")")
                    : code == 401 ? "iPhone cần mã PIN — bấm nút chỉnh ở ô camera để nhập" : "Không gửi được lệnh lấy nét tới iPhone")
            }
        }
    }

    // MARK: Điểm

    func score(_ f: (inout ScoreState) -> Void) {
        let old = settings.score
        f(&settings.score)
        if settings.score != old {
            undo.append(old)
            if undo.count > 100 { undo.removeFirst() }
        }
        refreshScore()
    }
    func undoScore() {
        guard let s = undo.popLast() else { return }
        settings.score = s
        refreshScore()
    }

    func refreshScore() {
        let s = settings
        let wide = CGFloat(spec.width)
        let clock = Self.clockFmt.string(from: Date())
        guard s.showScore else {
            if s.showClock {
                engine.setOverlay(ScoreGraphic.renderClock(clock, px: max(1, wide / 1920)), at: CGPoint(x: 0.985, y: 0.03))
            } else {
                engine.setOverlay(nil)
            }
            return
        }
        let st = ScoreGraphic.Style(title: s.title, titleScale: 1, logo: nil, clock: s.showClock ? clock : nil,
                                    px: max(1.5, wide / ScoreGraphic.refWidth))
        engine.setOverlay(ScoreGraphic.render(s.score, st), refWidth: ScoreGraphic.refWidth, at: CGPoint(x: 0.03, y: 0.05))
    }
    static let clockFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    // MARK: Live

    /// Live luôn 1080p 60 khung/giây, chỉ chọn bitrate 6/8/10/12 Mbps (như Tab).
    var spec: OutputSpec { OutputSpec(width: 1920, height: 1080, fps: 60, bitrate: settings.mbps * 1_000_000) }

    func pickDestination(_ d: Destination) {
        settings.destination = d
        streamKey = KeyStore.load(d)
    }

    func setBitrate(_ m: Int) {
        settings.mbps = m
        engine.setOutput(spec)
    }

    func goLive() {
        let d = settings.destination
        let server = d == .custom ? settings.customServer : d.server
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let t = RTMPTarget(server: server, key: key) else {
            message = key.isEmpty ? "Chưa dán khoá live (stream key)." : "Địa chỉ máy chủ live chưa đúng."
            return
        }
        if !KeyStore.save(d, key) { Log.write("live", "không lưu được khoá vào Keychain") }
        if !engine.goLive(t, spec) { message = "Không mở được bộ nén hình." }
        poll()
    }

    func stopLive() {
        engine.stopLive()
        poll()
    }

    // MARK: Đánh dấu + VAR

    func mark() {
        marks.append(nowUs())
        if marks.count > 50 { marks.removeFirst() }
        let t = Self.clockFmt.string(from: Date())
        Log.write("VAR", "đánh dấu \(t)")
        say("Đã đánh dấu \(t) — bấm CHECK VAR để xem lại")
    }

    /// Góc đang xem trong VAR.
    @Published var varCam = 0

    // MARK: VAR iPhone (hình gốc lưu trong iPhone)

    /// Dải đoạn tải của góc đang xem (thước thời gian).
    @Published private(set) var phoneStrip = [PhoneVarJob.PSeg]()
    /// Đang xem hình iPad tự ghi thay vì hình gốc iPhone.
    @Published private(set) var varFromPad = false
    /// Vì sao chưa có VAR iPhone.
    @Published private(set) var phoneWhy = ""
    private var phoneFrames = [Int: [RecFrame]]()
    private var phoneJob: PhoneVarJob?
    private var rebuildLater = false
    var hasPhoneVar: Bool { !(phoneFrames[varCam] ?? []).isEmpty }

    /// Bắt đầu tải hình gốc của góc đang xem (đã tải rồi thì thôi).
    private func startPhoneVar() {
        phoneJob?.cancel()
        phoneJob = nil
        phoneStrip = []
        phoneWhy = ""
        let i = varCam
        guard settings.cams[i].isIphone, let f = frozen[i], let a = f.frames.first, let b = f.frames.last else { return }
        if phoneFrames[i] != nil { return }
        let cam = engine.cameras[i]
        guard let off = cam.clockShared.value, let lat = cam.latencyUs, !cam.hostNow.value.isEmpty else {
            phoneWhy = "Chưa lấy được VAR iPhone — iPad chưa đo được giờ iPhone (Wi-Fi chậm / iPhone nóng). Ra Trực tiếp chờ ~30 s rồi bấm lại CHECK VAR"
            return
        }
        let j = PhoneVarJob(index: i, host: cam.hostNow.value, pin: settings.cams[i].pin, clockOffUs: off, latencyUs: lat, fromUs: a.wallUs, toUs: b.wallUs)
        j.onStrip = { [weak self] st in
            guard let self, self.phoneJob === j else { return }
            self.phoneStrip = st
        }
        j.onWhy = { [weak self] w in
            guard let self, self.phoneJob === j else { return }
            self.phoneWhy = w
        }
        j.onFrames = { [weak self] fr in
            guard let self, self.phoneJob === j else { return }
            self.phoneFrames[i] = fr
            guard !self.varFromPad, self.varCam == i else { return }
            if self.replay?.playing == true { self.rebuildLater = true } else { self.rebuildKeep() }
        }
        phoneJob = j
        j.start()
    }

    /// Nút nguồn VAR: hình gốc iPhone ↔ hình iPad tự ghi.
    func toggleVarSource() {
        guard hasPhoneVar else {
            message = phoneWhy.isEmpty ? "Chưa lấy được VAR iPhone — đang tải hoặc iPhone chưa sẵn sàng" : phoneWhy
            return
        }
        varFromPad.toggle()
        Log.write("VAR", "xem hình \(varFromPad ? "iPad ghi" : "iPhone ghi")")
        rebuildKeep()
    }

    private func rebuildKeep() { buildReplay(cursor: replay?.cursor, play: false) }

    /// Đoạn để mở VAR của 1 góc: có hình iPhone thì ghép vào.
    private func frames(for i: Int) -> [Int: Engine.Frozen] {
        guard let f = frozen[i] else { return [:] }
        guard !varFromPad, let p = phoneFrames[i], !p.isEmpty else { return [i: f] }
        return [i: Engine.Frozen(frames: PhoneVarJob.merge(base: f.frames, phone: p), syncUs: f.syncUs)]
    }

    func openVar(seconds: Int? = nil) {
        if let s = seconds { settings.varSeconds = s }
        let f = engine.freeze(windowUs: Int64(settings.varSeconds) * 1_000_000)
        guard !f.isEmpty else {
            say("Chưa ghi được hình nào — chờ camera kết nối vài giây rồi thử lại")
            return
        }
        frozen = f
        clockOffsetUs = Int64(Date().timeIntervalSince1970 * 1_000_000) - nowUs()
        snaps = Dictionary(uniqueKeysWithValues: f.keys.compactMap { i in tileViews[i].sink.snapshot().map { (i, $0) } })
        if f[varCam] == nil { varCam = f[active] != nil ? active : f.keys.sorted()[0] }
        phoneFrames = [:]
        varFromPad = false
        buildReplay(cursor: nil, play: false)
        startPhoneVar()
        // Con trỏ ở lần đánh dấu mới nhất trong đoạn (không có thì lùi 5 giây từ cuối)
        if let r = replay {
            let m = marks.last { $0 >= r.startUs && $0 <= r.endUs + 2_000_000 }
            r.seek(min(m ?? (r.endUs - 5_000_000), r.endUs))
        }
        Log.write("VAR", "mở \(settings.varSeconds) s, góc \(varCam + 1)")
    }

    func pickVarCam(_ i: Int) {
        guard i != varCam, frozen[i] != nil else { return }
        varCam = i
        buildReplay(cursor: replay?.cursor, play: replay?.playing ?? false)
        startPhoneVar()
    }

    private func buildReplay(cursor: Int64?, play: Bool) {
        replay?.close()
        let v = VideoView()
        v.zoomable = true
        let r = engine.openReplay([varCam], from: frames(for: varCam), views: [v])
        replay = r
        guard let r else { message = "Không đọc được đoạn đã ghi."; return }
        r.speed = settings.varSpeed
        if let cursor { r.seek(cursor) }
        if play { r.play() }
    }

    func setSpeed(_ s: Double) {
        settings.varSpeed = s
        replay?.speed = s
    }

    func closeVar() {
        phoneJob?.cancel()
        phoneJob = nil
        phoneFrames = [:]
        phoneStrip = []
        replay?.close()
        replay = nil
        frozen = [:]
        snaps = [:]
    }

    /// Giờ thật (HH:mm:ss.SSS) của 1 thời điểm trong VAR.
    func wallClock(_ t: Int64, ms: Bool) -> String {
        let d = Date(timeIntervalSince1970: Double(t + clockOffsetUs) / 1_000_000)
        let s = Self.clockFmt.string(from: d)
        guard ms else { return s }
        let m = Int((t + clockOffsetUs) / 1000 % 1000)
        return s + String(format: ".%03d", m)
    }
}
