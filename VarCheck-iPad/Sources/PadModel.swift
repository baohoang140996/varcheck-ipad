import Combine
import SwiftUI
import UIKit
import VarCheckCore

let APP_VERSION = "0.3"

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
    var scoreOpen = false
    var hideCams = false
    /// Bảng điểm trên live: cỡ (0.5–2), vị trí 0…1 trong phần trống, cỡ chữ tên giải.
    var scoreScale = 1.0
    var scoreX = 0.03
    var scoreY = 0.05
    var titleScale = 1.0
    /// Ghi hình VAR: 0 cả hai · 1 chỉ iPad · 2 chỉ iPhone.
    var varRecord = 0
    /// Tiếng live: false = theo hình đang lên sóng, true = trộn mic các camera trong [mixCams].
    var audioMix = false
    var mixCams = [Int]()
    /// Danh sách thành viên (tên in hoa) để chọn vào ô sân.
    var players = [String]()
    /// Bề ngang cột nút màn VAR (điểm).
    var varColW = 250.0

    init() {}

    enum CodingKeys: String, CodingKey {
        case cams, score, title, showScore, showClock, destination, customServer, mbps, varSeconds, varSpeed, split, rightFrac, timelineFrac, scoreOpen, hideCams
        case scoreScale, scoreX, scoreY, titleScale, varRecord, audioMix, mixCams, players, varColW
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
        scoreScale = get(.scoreScale, scoreScale)
        scoreX = get(.scoreX, scoreX)
        scoreY = get(.scoreY, scoreY)
        titleScale = get(.titleScale, titleScale)
        varRecord = get(.varRecord, varRecord)
        audioMix = get(.audioMix, audioMix)
        mixCams = get(.mixCams, mixCams)
        players = get(.players, players)
        varColW = get(.varColW, varColW)
    }
}

/// 1 lần bấm ĐÁNH DẤU: giữ 20 giây hình của mọi camera đang ghi (giữ 15 lần gần nhất, như Tab).
struct SavedMark: Identifiable {
    let id = UUID()
    let at: Date
    let us: Int64
    let frozen: [Int: Engine.Frozen]
    let snaps: [Int: CGImage]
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
    @Published private(set) var savedMarks = [SavedMark]()
    /// Mức phóng của từng ô camera (chụm 2 ngón / chạm đúp).
    @Published var tileZoom = [CGFloat](repeating: 1, count: Engine.cameraCount)
    @Published private(set) var thermal = ProcessInfo.ThermalState.nominal
    /// Lúc bấm live (bỏ qua bấm dừng trong 4 giây đầu, như Tab).
    private(set) var liveAt = Date.distantPast
    let remote = ScoreRemote()
    private var varRecordSent = [Int: String]()
    private var minuteTick = 0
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
            v.zoomable = true
            v.onClick = { [weak self] in self?.cut(i) }
            v.onTap = { [weak self] _, hold in if hold { self?.cut(i) } }
            v.onZoom = { [weak self] k in self?.tileZoom[i] = k }
        }
        programView.zoomable = false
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
        applyAudio()
        remote.state = { [weak self] in MainActor.assumeIsolated { self?.remoteState() ?? [:] } }
        remote.act = { [weak self] a in MainActor.assumeIsolated { self?.remoteAct(a) } }
        remote.start()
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
        thermal = ProcessInfo.processInfo.thermalState
        minuteTick += 1
        if minuteTick % 120 == 0 { varRecordSent = [:] }
        sendVarRecord()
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

    /// Thêm camera iPhone theo IP (giữ cho chỗ cũ gọi).
    func addCamera(name: String, address: String, varOnly: Bool, main: Bool) -> String? {
        var c = CamConfig(name: name.trimmingCharacters(in: .whitespaces), address: address.trimmingCharacters(in: .whitespaces))
        c.varOnly = varOnly
        return saveCamera(nil, c, secret: nil, main: main)
    }

    /// Thêm ([i] = nil) hoặc sửa 1 camera từ hộp camera. [secret] = mật khẩu camera IP (Keychain). Trả lời báo lỗi (nil = được).
    func saveCamera(_ i: Int?, _ c0: CamConfig, secret: String?, main: Bool) -> String? {
        var c = c0
        c.address = c.address.trimmingCharacters(in: .whitespaces)
        if c.kind == .iphone || c.serial.isEmpty || !c.address.isEmpty {
            guard Self.validIP(c.address) else { return c.kind == .iphone ? "Địa chỉ IP chưa đúng (ví dụ 192.168.1.92)" : "IP camera chưa đúng (vd 192.168.1.20)" }
        }
        if let k = settings.cams.firstIndex(where: { $0.isSet && $0.address == c.address && !c.address.isEmpty }), k != i { return "Camera này đã có ở \(camName(k))" }
        if let s = secret, c.kind != .iphone { CamSecret.save(c.secretID, s) }
        guard let slot = i ?? emptySlot else { return "Đã dùng hết \(Engine.cameraCount) ô camera" }
        settings.cams[slot] = c
        engine.cameras[slot].set(c)
        if main, slot != 0 {
            // Camera chính: lên ô đầu, các ô khác lùi lại
            var cams = settings.cams.filter { $0.isSet }
            if let k = cams.firstIndex(of: c) { cams.remove(at: k) }
            cams.insert(c, at: 0)
            while cams.count < Engine.cameraCount { cams.append(CamConfig()) }
            settings.cams = cams
            for (k, cc) in cams.enumerated() { engine.cameras[k].set(cc) }
            active = 0
        }
        if c.varOnly, active == slot, let o = setCams.first(where: { !settings.cams[$0].varOnly && camStats[$0].live }) { cut(o) }
        nearby.removeAll { $0.address == c.address }
        Log.write("camera", "\(i == nil ? "thêm" : "sửa") \(c.label) \(c.varOnly ? "(chỉ Check VAR)" : "")")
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
        let k = min(2, max(0.5, s.scoreScale))
        let st = ScoreGraphic.Style(title: s.title, titleScale: CGFloat(s.titleScale), logo: nil, clock: s.showClock ? clock : nil,
                                    px: max(1.5, wide / ScoreGraphic.refWidth * CGFloat(k)))
        engine.setOverlay(ScoreGraphic.render(s.score, st), refWidth: ScoreGraphic.refWidth / CGFloat(k), at: CGPoint(x: s.scoreX, y: s.scoreY))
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

    @discardableResult
    func goLive() -> Bool {
        let d = settings.destination
        let server = d == .custom ? settings.customServer : d.server
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let t = RTMPTarget(server: server, key: key) else {
            message = key.isEmpty ? "Chưa dán khoá live (stream key) cho \(d.short) — bấm ⚙ Live tổng để dán." : "Địa chỉ máy chủ live chưa đúng."
            return false
        }
        if !KeyStore.save(d, key) { Log.write("live", "không lưu được khoá vào Keychain") }
        guard engine.goLive(t, spec) else { message = "Không mở được bộ nén hình."; return false }
        liveAt = Date()
        poll()
        return true
    }

    func stopLive() {
        engine.stopLive()
        poll()
    }

    // MARK: Đánh dấu + VAR

    func mark() {
        let now = nowUs()
        marks.append(now)
        if marks.count > 50 { marks.removeFirst() }
        let t = Self.clockFmt.string(from: Date())
        let f = engine.freeze(windowUs: 20_000_000)
        if !f.isEmpty {
            let sn = Dictionary(uniqueKeysWithValues: f.keys.compactMap { i in tileViews[i].sink.snapshot().map { (i, $0) } })
            savedMarks.insert(SavedMark(at: Date(), us: now, frozen: f, snaps: sn), at: 0)
            if savedMarks.count > 15 { savedMarks.removeLast() }
        }
        Log.write("VAR", "đánh dấu \(t), giữ \(f.count) camera")
        say("Đã đánh dấu \(t) — giữ 20 giây của \(f.count) camera")
    }

    func clearMarks() { savedMarks = [] }

    /// Mở 1 tình huống đã đánh dấu trong màn CHECK VAR.
    func openMark(_ mk: SavedMark) {
        frozen = mk.frozen
        snaps = mk.snaps
        clockOffsetUs = Int64(mk.at.timeIntervalSince1970 * 1_000_000) - mk.us
        if frozen[varCam] == nil { varCam = frozen[active] != nil ? active : frozen.keys.sorted()[0] }
        phoneFrames = [:]
        phoneLines = [:]
        phoneBounces = [:]
        autoJumpCam = varCam
        autoJumpBefore = mk.us + 1_000_000
        varFromPad = false
        buildReplay(cursor: nil, play: false)
        startPhoneVar()
        if let r = replay { r.seek(max(r.startUs, min(mk.us, r.endUs) - 6_000_000)) }
        Log.write("VAR", "mở tình huống \(Self.clockFmt.string(from: mk.at))")
    }

    /// Nút 🛠: dựng lại đoạn đang xem (khi hình đen / đứng).
    func repairVar() {
        guard replay != nil else { return }
        Log.write("VAR", "gỡ lỗi: dựng lại góc \(varCam + 1)")
        rebuildKeep()
        say("Đã dựng lại hình VAR")
    }

    // MARK: Ghi hình VAR trên iPhone, tiếng, thành viên

    /// Báo iPhone có tự ghi VAR không ("Chỉ iPad" thì không), như Tab gửi mỗi phút.
    private func sendVarRecord() {
        let on = settings.varRecord != 1
        for i in setCams where settings.cams[i].isIphone && camStats[i].live {
            let h = engine.cameras[i].hostNow.value
            let key = "\(h)|\(on)"
            guard !h.isEmpty, varRecordSent[i] != key else { continue }
            varRecordSent[i] = key
            VarCamHTTP.call(h, "POST", "/settings", ["varRecord": on, "clock": false], pin: settings.cams[i].pin, timeout: 3) { _, _ in }
        }
    }

    func setVarRecord(_ m: Int) {
        settings.varRecord = m
        varRecordSent = [:]
        sendVarRecord()
    }

    func applyAudio() {
        engine.mixer.set(mode: settings.audioMix ? .mix(Set(settings.mixCams)) : .follow)
    }

    var audioLabel: String { settings.audioMix ? "trộn \(settings.mixCams.filter { settings.cams.indices.contains($0) && settings.cams[$0].isSet }.count) mic" : "theo hình" }

    /// Nhập file sao lưu của app Quỹ Pickleball → danh sách thành viên.
    func importQuy(_ data: Data) -> String {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any], d["app"] as? String == "pickleball-quy",
              let hist = d["history"] as? [String: Any], let sessions = hist["sessions"] as? [[String: Any]] else {
            return "Không phải file sao lưu Quỹ Pickleball"
        }
        var names = [String]()
        for se in sessions {
            for p in se["players"] as? [[String: Any]] ?? [] {
                let n = (p["name"] as? String ?? "").replacingOccurrences(of: "/", with: " ").trimmingCharacters(in: .whitespaces)
                if !n.isEmpty, !names.contains(where: { $0.lowercased() == n.lowercased() }) { names.append(n) }
            }
        }
        var added = 0
        for n in names {
            let up = n.uppercased()
            if !settings.players.contains(where: { $0.lowercased() == up.lowercased() }) { settings.players.append(up); added += 1 }
        }
        return "\(names.count) người trong file · thêm mới \(added)."
    }

    func addPlayer(_ n: String) {
        let up = n.trimmingCharacters(in: .whitespaces).uppercased()
        guard !up.isEmpty, !settings.players.contains(up) else { return }
        settings.players.append(up)
    }

    func removePlayer(_ n: String) { settings.players.removeAll { $0 == n } }

    // MARK: Bấm điểm trên điện thoại

    private func remoteState() -> [String: Any] {
        let s = settings.score
        return ["names": s.names, "scores": s.scores, "serving": s.serving, "server": s.server, "firstServe": s.firstServe,
                "games": s.games, "target": s.target, "gameWinner": s.gameWinner ?? -1, "call": s.call,
                "serverName": s.currentServer.name, "serverOnRight": s.serverOnRight]
    }

    private func remoteAct(_ a: String) -> String? {
        let s = settings.score
        switch a {
        case "serve", "recv":
            guard s.gameWinner == nil else { return "Ván đã xong — bấm Ván mới" }
            score { $0.rallyWon(a == "serve" ? $0.serving : $0.receiving) }
        case "undo":
            guard canUndo else { return "Không còn gì để hoàn tác" }
            undoScore()
        case "game": score { $0.newGame() }
        default: return "Lệnh lạ"
        }
        return nil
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
    /// Camera vạch: vạch đã căn + các lần bóng nảy iPhone dò được, theo từng góc.
    @Published private(set) var phoneLines = [Int: PadLine]()
    @Published private(set) var phoneBounces = [Int: [PadBounce]]()
    /// Vẽ vạch đè lên hình VAR (nút 📏).
    @Published var showLine = true { didSet { applyLineOverlay() } }
    private weak var replayView: VideoView?
    /// Vừa mở VAR: khi có danh sách bóng nảy của góc này thì tự nhảy tới lần nảy gần nhất trước [autoJumpBefore].
    private var autoJumpCam: Int?
    private var autoJumpBefore: Int64 = .max
    var varLine: PadLine? { phoneLines[varCam] }
    var varBounces: [PadBounce] { phoneBounces[varCam] ?? [] }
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
        j.onLine = { [weak self] l in
            guard let self, self.phoneJob === j else { return }
            if let l { self.phoneLines[i] = l } else { self.phoneLines[i] = nil }
            self.applyLineOverlay()
        }
        j.onBounces = { [weak self] b in
            guard let self, self.phoneJob === j else { return }
            self.phoneBounces[i] = b
            guard self.autoJumpCam == i, self.varCam == i, let r = self.replay, !r.playing else { return }
            self.autoJumpCam = nil
            if let t = b.last(where: { $0.us <= self.autoJumpBefore && $0.us >= r.startUs })?.us {
                r.seek(t)
                self.say("Nhảy tới lần bóng nảy gần vạch lúc \(self.wallClock(t, ms: true))")
            }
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
        phoneLines = [:]
        phoneBounces = [:]
        autoJumpCam = varCam
        autoJumpBefore = .max
        varFromPad = false
        buildReplay(cursor: nil, play: false)
        startPhoneVar()
        // Con trỏ ở lần đánh dấu mới nhất trong đoạn (không có thì lùi 5 giây từ cuối)
        if let r = replay {
            let m = marks.last { $0 >= r.startUs && $0 <= r.endUs + 2_000_000 }
            r.seek(min(m ?? (r.endUs - 6_000_000), r.endUs))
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
        replayView = v
        applyLineOverlay()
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
        phoneLines = [:]
        phoneBounces = [:]
        autoJumpCam = nil
        phoneStrip = []
        replay?.close()
        replay = nil
        frozen = [:]
        snaps = [:]
    }

    // MARK: Camera vạch trong VAR

    private func applyLineOverlay() {
        replayView?.lineMarks = showLine ? varLine.map { [$0.a, $0.b] } : nil
    }

    /// Lần nảy trùng con trỏ (trong nửa khung hình).
    func bounce(at t: Int64, frameUs: Int64) -> PadBounce? {
        let tol = max(10_000, frameUs / 2 + 2_000)
        return varBounces.min { abs($0.us - t) < abs($1.us - t) }.flatMap { abs($0.us - t) <= tol ? $0 : nil }
    }

    /// Vẽ vòng tròn chỗ bóng chạm đất đúng lúc nảy.
    func updateBounceDot(_ t: Int64, frameUs: Int64) {
        guard let v = replayView else { return }
        if showLine, let b = bounce(at: t, frameUs: frameUs) {
            let c: UIColor = b.verdict == "in" ? UIColor(red: 0.18, green: 0.8, blue: 0.44, alpha: 1)
                : b.verdict == "out" ? UIColor(red: 0.91, green: 0.3, blue: 0.24, alpha: 1) : UIColor(red: 0.96, green: 0.72, blue: 0.25, alpha: 1)
            if v.bounceDot?.p != b.p || v.bounceDot?.color != c { v.bounceDot = (b.p, b.r, c) }
        } else if v.bounceDot != nil {
            v.bounceDot = nil
        }
    }

    /// Nút ◀ Nảy / Nảy ▶: nhảy tới lần bóng nảy trước / sau con trỏ.
    func jumpBounce(_ dir: Int) {
        guard let r = replay else { return }
        let c = r.cursor
        let t = dir < 0 ? varBounces.last(where: { $0.us < c - 5_000 })?.us : varBounces.first(where: { $0.us > c + 5_000 })?.us
        guard let t else { say(dir < 0 ? "Không còn lần nảy nào trước đó" : "Không còn lần nảy nào sau đó"); return }
        r.pause()
        r.seek(t)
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
