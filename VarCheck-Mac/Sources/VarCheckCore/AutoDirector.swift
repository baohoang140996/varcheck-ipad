import Foundation

/// 1 người camera nhìn thấy; mọi toạ độ 0…1 trên hình.
public struct AutoPerson {
    /// Điểm chân (giữa cạnh dưới khung).
    public var x: Float, y: Float
    /// Khung người: trái, trên, phải, dưới. nil = không rõ (không tính được chiều cao).
    public var box: (left: Float, top: Float, right: Float, bottom: Float)?
    /// Màu áo R,G,B rồi màu quần R,G,B (0…255): 0, 3 hoặc 6 số.
    public var colors: [Float]
    /// Độ cao tay vợt so với vai; điểm bóng trong tay (0…1). nil = không đọc được.
    public var arm: Float?, ball: Float?

    public init(x: Float, y: Float, box: (left: Float, top: Float, right: Float, bottom: Float)? = nil, colors: [Float] = [],
                arm: Float? = nil, ball: Float? = nil) {
        self.x = x; self.y = y; self.box = box; self.colors = colors; self.arm = arm; self.ball = ball
    }

    /// 1 phần tử "p" trong trả lời `/vision` của VAR Cam: [chân x,y, trái,trên,phải,dưới, màu (0/3/6 số), tay, bóng].
    public init?(vision a: [Double]) {
        guard a.count >= 8, a.allSatisfy(\.isFinite) else { return nil }
        let v = a.map { Float($0) }, n = v.count
        self.init(x: v[0], y: v[1], box: (v[2], v[3], v[4], v[5]), colors: Array(v[6..<(n - 2)]),
                  arm: v[n - 2] > -90 ? v[n - 2] : nil, ball: v[n - 1] >= 0 ? v[n - 1] : nil)
    }
}

/// 1 camera đưa cho AI. Phía sân: 0 = nửa trái trên bản đồ sân, 1 = nửa phải.
public struct AutoCam: Equatable {
    public enum Spot: Equatable {
        /// Góc sân / sau vạch cuối ở phía này: tính điểm + chuyển góc theo đội giao.
        case corner(side: Int, court: AutoCourt)
        /// Camera cuối sân dành riêng để tính điểm (có nó thì chỉ tính theo nó), không đưa lên hình theo đội giao.
        case end(side: Int, court: AutoCourt)
        /// Đầu lưới: đủ 4 người trong vùng thì lên hình. [scans] = iPhone này có quét người; không thì dựa vào 2 camera góc.
        case kitchen(zone: KitchenZone, scans: Bool = true)
    }
    public let id: String, name: String, spot: Spot
    /// Camera góc ở nửa TRÊN sơ đồ sân (Góc trên – …)? nil = không rõ. Sơ đồ: đội phía 0 bên trái, phía 1 bên phải.
    public let top: Bool?
    public init(id: String, name: String, spot: Spot, top: Bool? = nil) { self.id = id; self.name = name; self.spot = spot; self.top = top }

    var court: (side: Int, map: AutoCourt)? {
        switch spot {
        case .corner(let s, let c), .end(let s, let c): return (s, c)
        case .kitchen: return nil
        }
    }
    var isCornerSpot: Bool { if case .corner = spot { return true } else { return false } }
}

/// AI tính điểm + tự chuyển cảnh, từ danh sách người iPhone quét được. Cùng quyết định với AutoDirector của bản Android.
///
/// Không có luồng, không đọc đồng hồ: mọi hàm gọi trên CÙNG 1 luồng, giờ đưa vào bằng ms tăng dần và > 0 (vd đồng hồ từ lúc bật máy).
/// Kết quả trả ngay trong lúc gọi `feed` / `tick` qua các closure `on…`.
///
///  - `feed` mỗi lần có kết quả quét, `tick` vài lần / giây.
///  - Tính điểm chỉ chạy khi `scoring` bật VÀ đã `startMatch` (giao thử trước trận không tính).
///  - Người dùng đổi tỉ số (chấm tay, hoàn tác, đổi tên, đổi sân, ván mới…) → gọi `scoreEdited`; không gọi lại cho tỉ số từ `onScore`.
public final class AutoDirector {
    // MARK: Kết quả

    /// AI đổi tỉ số: tỉ số mới + lý do.
    public var onScore: (ScoreState, String) -> Void = { _, _ in }
    /// Nên đưa camera này lên hình + lý do.
    public var onCut: (String, String) -> Void = { _, _ in }
    /// 1 dòng trạng thái ngắn đang hiện.
    public var onStatus: (String) -> Void = { _ in }
    /// Nhật ký AI cho người dùng (mỗi lượt giao, mỗi lần giữ / đổi điểm).
    public var onEvent: (String) -> Void = { _ in }
    /// Gỡ lỗi.
    public var onLog: (String) -> Void = { _ in }

    // MARK: Trạng thái

    public private(set) var scoring = false
    public private(set) var cutting = false
    public private(set) var matchStarted = false
    /// Tỉ số AI đang giữ (luôn bằng tỉ số trên bảng nếu gọi đủ `scoreEdited`).
    public var score: ScoreState { engine.score }
    /// Đang xem VAR → không nhìn, không tính, không chuyển cảnh.
    public var paused = false

    private var cams: [AutoCam] = []
    /// Camera đang có hình; nil = chưa biết (coi như tất cả).
    private var alive: Set<String>?
    private var active: String?
    private var now = 0
    private let engine = ScoringEngine()
    private let fusion = CamFusion(), angle = ServeAngleRule(), kitchen = KitchenRule()
    private var scorers: [String: CourtScorer] = [:]
    private var lastFeed: [String: Int] = [:]
    private var recorder: MatchRecorder?
    private var lastStatus = ""

    private var lastCut = Int.min / 2, manualUntil = Int.min / 2
    /// Thế giao gần nhất: người giao đứng ô phải?
    private var serveRight: Bool?
    private var inKitchen = false, kitchenLook = Int.min / 2, kitchenAt = Int.min / 2, backTo: String?
    /// Cách cũ cho camera bếp không quét người: số người sát lưới theo từng camera góc.
    private var netCount: [String: (ms: Int, n: Int)] = [:], dinkSince = 0, dinkOffSince = 0
    private var inside: [String: (ms: Int, n: Int)] = [:], emptySince = 0, courtEmpty = false

    private static let staleMs = 2_000, manualPauseMs = 10_000, serveCutGapMs = 1_000, kitchenGapMs = 600, kitchenLostMs = 2_500
    private static let outFt: Float = 9

    public init() {
        engine.onApply = { [unowned self] s, why in
            recorder?.event("R", now, "\(s.call)|\(s.names[s.serving])|\(why)")
            onEvent("✅ \(why) → \(s.call)")
            onScore(s, why)
        }
        engine.onEvent = { [unowned self] in onEvent($0) }
        engine.onLog = { [unowned self] in onLog($0) }
    }

    private var running: Bool { scoring || cutting }
    private var counting: Bool { scoring && matchStarted }
    private func isAlive(_ id: String) -> Bool { alive?.contains(id) ?? true }
    /// Camera nhìn sân đang có hình (không cái nào có hình thì lấy tất cả).
    private var courtCams: [AutoCam] {
        let all = cams.filter { $0.court != nil }, ok = all.filter { isAlive($0.id) }
        return ok.isEmpty ? all : ok
    }
    private var kitchenCam: (cam: AutoCam, zone: KitchenZone, scans: Bool)? {
        for c in cams { if case .kitchen(let z, let s) = c.spot { return (c, z, s) } }
        return nil
    }

    // MARK: Điều khiển

    /// Đặt lại danh sách camera (gọi mỗi khi đổi chỗ đặt / kẻ lại sân). Camera không đổi thì giữ nguyên theo dõi.
    public func configure(_ new: [AutoCam]) {
        guard new != cams else { return }
        let old = cams
        cams = new
        func side(_ l: [AutoCam], _ id: String) -> Int? { l.first { $0.id == id }?.court?.side }
        for id in Array(scorers.keys) where old.first(where: { $0.id == id }) != new.first(where: { $0.id == id }) { scorers[id] = nil }
        if old.contains(where: { $0.court != nil && side(new, $0.id) != $0.court?.side }) { fusion.reset() }
        netCount = [:]; inside = [:]
        angle.reset(); resetKitchen()
    }

    /// Bật / tắt AI tính điểm. Bật lại giữa trận = chưa có lượt giao trước để so (như bản Android).
    public func setScoring(_ on: Bool, nowMs: Int) {
        now = nowMs
        change { scoring = on }
    }

    /// Bật / tắt tự chuyển cảnh.
    public func setCutting(_ on: Bool, nowMs: Int) {
        guard on != cutting else { return }
        now = nowMs
        change { cutting = on }
        resetKitchen()
    }

    /// Người dùng bấm bắt đầu trận với tỉ số đang có trên bảng.
    public func startMatch(_ s: ScoreState, nowMs: Int) {
        now = nowMs
        change { matchStarted = false }
        engine.score = s
        change { matchStarted = true }
        onStatus("▶ trận bắt đầu — chờ pha giao")
    }

    /// Trận mới: quên 4 người cũ, chờ `startMatch`.
    public func newMatch(_ s: ScoreState, nowMs: Int) {
        now = nowMs
        change { matchStarted = false }
        edit(s)
        forgetPlayers()
    }

    /// Người dùng vừa đổi tỉ số. Chấm tay = trận đã chạy; đưa về đầu trận (0-0-2) = trận mới, chờ `startMatch`.
    /// [undo] = hoàn tác (không đổi trạng thái trận).
    public func scoreEdited(_ s: ScoreState, undo: Bool = false, nowMs: Int) {
        guard s != engine.score else { return }
        if !undo && s.isStart && !engine.score.isStart { newMatch(s, nowMs: nowMs); return }
        now = nowMs
        edit(s)
        if !undo && !s.isStart && !matchStarted { change { matchStarted = true } }
        if counting { onEvent((undo ? "↶ hoàn tác" : "✋ chấm tay") + " → \(s.call)") }
    }

    /// Người dùng tự chuyển hình → nhường tay 10 s.
    public func manualCut(nowMs: Int) {
        guard running else { return }
        inKitchen = false
        manualUntil = nowMs + Self.manualPauseMs
        status("tạm nhường tay 10 giây")
    }

    private func edit(_ s: ScoreState) {
        engine.score = s
        engine.manualReset()
        recorder?.event("M", now, s.recJSON)
    }

    private func forgetPlayers() { scorers = [:]; fusion.reset() }

    /// Đổi 1 công tắc; tính điểm vừa chạy / vừa dừng thì làm mới phần theo dõi + ghi dòng A.
    private func change(_ f: () -> Void) {
        let was = counting, ran = running
        f()
        if running != ran {
            netCount = [:]; inside = [:]; lastFeed = [:]
            angle.reset(); resetKitchen()
            if running { status("đang chờ thế giao bóng…") } else { lastStatus = "" }
        }
        guard counting != was else { return }
        recorder?.event("A", now, counting ? "1" : "0", engine.score.recJSON)
        emptySince = 0; courtEmpty = false
        if counting { engine.manualReset(); forgetPlayers() }
    }

    // MARK: Ghi trận

    /// Bắt đầu ghi: mỗi dòng (không có xuống dòng) gọi [line] 1 lần. [wallMs] = giờ thật, ms từ 1970.
    public func startRecording(nowMs: Int, wallMs: Int, line: @escaping (String) -> Void) {
        let r = MatchRecorder(line: line)
        recorder = r
        r.event("H", nowMs, "\(wallMs)")
        for (id, s) in scorers.sorted(by: { $0.key < $1.key }) { r.event("C", nowMs, MatchRecorder.id(id), s.corner ? "1" : "0") }
        r.event("A", nowMs, counting ? "1" : "0", engine.score.recJSON)
    }

    /// Như trên, ghi vào file đang mở (người gọi tự đóng).
    public func startRecording(nowMs: Int, wallMs: Int, to file: FileHandle) {
        startRecording(nowMs: nowMs, wallMs: wallMs) { try? file.write(contentsOf: Data(($0 + "\n").utf8)) }
    }

    public func stopRecording() { recorder = nil }

    // MARK: Dữ liệu vào

    /// Gọi vài lần / giây. [aliveCams] = camera đang có hình, [activeCam] = camera đang lên hình (hoặc đang chuyển tới).
    public func tick(nowMs: Int, aliveCams: Set<String>, activeCam: String?) {
        now = nowMs
        alive = aliveCams
        active = activeCam
        guard cutting, let k = kitchenCam, k.scans else { return }
        if paused { kitchenLook = nowMs; return }
        if inKitchen && (!isAlive(k.cam.id) || nowMs - kitchenLook > Self.kitchenLostMs) {
            kitchen.reset()
            leaveKitchen(nowMs, "camera bếp mất tín hiệu")
        }
    }

    /// Kết quả 1 lần quét người của camera [camId] chụp lúc [atMs]. [nowMs] = giờ hiện tại (bỏ trống = [atMs]);
    /// kết quả cũ hơn 2 s hoặc không mới hơn lần trước thì bỏ.
    public func feed(_ camId: String, atMs: Int, people: [AutoPerson], nowMs: Int? = nil) {
        guard running, !paused else { return }
        now = nowMs ?? max(now, atMs)
        let at = min(atMs, now)
        let cam = courtCams.first { $0.id == camId }
        let k = kitchenCam.flatMap { $0.cam.id == camId && $0.scans ? $0 : nil }
        guard cam != nil || k != nil, at > lastFeed[camId] ?? Int.min, now - at <= Self.staleMs else { return }
        lastFeed[camId] = at
        if let cam, let c = cam.court { look(cam, c.side, c.map, people, at) } else if let k { lookKitchen(k.cam, k.zone, people, at) }
    }

    // MARK: Camera nhìn sân

    private func look(_ cam: AutoCam, _ side: Int, _ map: AutoCourt, _ people: [AutoPerson], _ at: Int) {
        let W = AutoCourt.width, L = AutoCourt.length, NET = AutoCourt.net
        // Chân người → toạ độ sân; bỏ người ngoài sân
        let dets = people.compactMap { p -> CourtScorer.Det? in
            let c = map.court(p.x, p.y)
            guard (-Self.outFt...W + Self.outFt).contains(c.x), (-12...L + 12).contains(c.y) else { return nil }
            var sig = p.colors.count >= 6 ? Array(p.colors.prefix(6)) : p.colors.count >= 3 ? Array(p.colors.prefix(3)) : nil
            if sig?.count == 6, let h = Self.height(map, p, c) { sig!.append(h) }
            return .init(x: c.x, y: c.y, sig: sig, arm: p.arm, ball: p.ball)
        }
        netCount[cam.id] = (at, dets.filter { abs($0.y - NET) < 10 }.count)
        inside[cam.id] = (at, dets.filter { (-1...W + 1).contains($0.x) && (-1...L + 1).contains($0.y) }.count)
        watchEmptyCourt(at)

        let sc: CourtScorer
        if let s = scorers[cam.id] { sc = s } else {
            sc = CourtScorer(camKey: Int(JavaOrder.hash(cam.id) & 0xfff) * 10_000, nearSide: side)
            sc.corner = map.isCorner
            scorers[cam.id] = sc
            recorder?.event("C", at, MatchRecorder.id(cam.id), sc.corner ? "1" : "0")
        }
        recorder?.frame(at, cam.id, nearSide: side, dets)
        let o = sc.step(at, dets)
        for l in o.logs { onLog("\(cam.name): \(l)") }
        // Có camera cuối sân → chỉ tính theo camera đó
        let pinned = courtCams.first { !$0.isCornerSpot }?.id
        let f = fusion.step(at, cam.id, nearSide: side, full: sc.tracker.full(at, within: 1_000), pinned: pinned,
                            serve: o.serve, rallyStarted: o.rallyStarted, gameEnd: o.gameEnd != nil)
        if counting && f.gameEnd {
            recorder?.event("N", at, "")
            engine.onNetMeet()
        }
        if o.formNear != nil, let r = o.formRight { serveRight = r }
        if let s = angle.step(at, cam.id, nearSide: side, formNear: o.formNear), cutting { serveCut(s, at) }
        if counting {
            if f.rallyStarted { onEvent("🏃 đang đánh — điểm sẽ lên khi 2 đội vào thế giao tiếp") }
            for s in f.serves {
                onStatus("thấy \(score.names[score.teamOnSide(s.side)]) giao")
                engine.onServe(s, nowMs: at)
            }
        }
        guard cutting else { return }
        if let k = kitchenCam { if !k.scans { countAtNet(k.cam, at) } } else { inKitchen = false }
        if at - lastCut > 3_000 && at - angle.stanceMs > 3_000 && !inKitchen { status("đang chờ thế giao bóng…") }
    }

    /// Chiều cao người (ft, gần đúng): cao khung / số điểm ảnh của 1 ft sân tại chỗ chân đứng → phân biệt 2 người mặc giống nhau.
    private static func height(_ map: AutoCourt, _ p: AutoPerson, _ c: (x: Float, y: Float)) -> Float? {
        guard let b = p.box else { return nil }
        let o = map.image(c.x, c.y)
        func px(_ q: (x: Float, y: Float)) -> Float { autoHypot((q.x - o.x) * 1280, (q.y - o.y) * 720) }
        let s = max(px(map.image(c.x + 1, c.y)), px(map.image(c.x, c.y + 1)))
        guard s >= 1 else { return nil }
        let h = (b.bottom - b.top) * 720 / s
        return (3...8).contains(h) ? h : nil
    }

    /// Sân trống ≥ 20 s = hội ý / nghỉ: chỉ báo trạng thái, giữ nguyên tỉ số.
    private func watchEmptyCourt(_ at: Int) {
        guard counting else { return }
        let n = inside.values.filter { at - $0.ms < 3_000 }.map(\.n).max() ?? 0
        if n > 0 {
            emptySince = 0
            if courtEmpty { courtEmpty = false; onStatus("hết nghỉ — chờ thế giao") }
        } else if emptySince == 0 { emptySince = at }
        else if at - emptySince >= 20_000 && !courtEmpty {
            courtEmpty = true
            onStatus(score.matchWinner != nil ? "🏆 hết trận — lượt giao tới là trận mới"
                : score.gameWinner != nil ? "hết ván — lượt giao tới là ván mới" : "⏸ hội ý / tạm dừng (trận chưa xong), giữ \(score.call)")
        }
    }

    // MARK: Chuyển cảnh

    private func cut(_ cam: AutoCam, _ why: String, _ at: Int) {
        lastCut = at
        active = cam.id
        onCut(cam.id, why)
        status("\(why) → \(cam.name)")
    }

    /// Đội phía [side] đang đứng thế giao → camera góc phía đội nhận.
    private func serveCut(_ side: Int, _ at: Int) {
        let recv = 1 - side
        let l = courtCams.filter { $0.isCornerSpot && $0.court?.side == recv }
        // Phía nhận có 2 góc → lấy góc cùng nửa sân với người nhận bóng. Giao chéo: người nhận đứng ô cùng tên (phải/trái)
        // với người giao, nhìn từ đội mình. Trên sơ đồ, "phải" của đội bên trái = nửa dưới, của đội bên phải = nửa trên.
        let recvTop = serveRight.map { (recv == 1) == $0 }
        guard at >= manualUntil, let c = l.first(where: { recvTop != nil && $0.top == recvTop }) ?? l.first else { return }
        if active == c.id { inKitchen = false; status("đang hiện \(c.name) (phía đội nhận bóng)"); return }
        guard at - lastCut >= Self.serveCutGapMs else { return }
        inKitchen = false
        cut(c, "phía đội nhận bóng", at)
    }

    private func resetKitchen() { kitchen.reset(); kitchenLook = now; dinkSince = 0; dinkOffSince = 0; inKitchen = false }

    private func enterKitchen(_ k: AutoCam, _ why: String, _ at: Int) {
        backTo = active.flatMap { a in courtCams.contains { $0.id == a } ? a : nil }
        inKitchen = true; kitchenAt = at
        cut(k, why, at)
    }

    private func leaveKitchen(_ at: Int, _ why: String) {
        inKitchen = false
        let l = courtCams
        guard let back = l.first(where: { $0.id == backTo }) ?? l.first(where: \.isCornerSpot) ?? l.first else { return }
        cut(back, why, at)
    }

    /// Camera bếp tự quét người: đủ 4 người trong vùng sân → lên hình.
    private func lookKitchen(_ k: AutoCam, _ zone: KitchenZone, _ people: [AutoPerson], _ at: Int) {
        kitchenLook = now
        guard cutting else { return }
        let ps = people.map { KitchenRule.P(x: $0.x, left: $0.box?.left ?? $0.x, right: $0.box?.right ?? $0.x, y: $0.y) }
        let full = kitchen.step(at, ps.filter(zone.counts), outside: ps.filter { !zone.counts($0) })
        if inKitchen && active != k.id { inKitchen = false }
        if full && active == k.id && !inKitchen { inKitchen = true; kitchenAt = at } // người dùng tự bấm sang từ trước
        if inKitchen {
            if !full && at - lastCut >= Self.kitchenGapMs { leaveKitchen(at, "không còn đủ 4 người") }
        } else if full && isAlive(k.id) && at >= manualUntil && at - lastCut >= Self.kitchenGapMs && at - angle.stanceMs >= ServeAngleRule.serveHoldMs {
            enterKitchen(k, "đủ 4 người", at) // đang đứng thế giao / bóng giao đang bay thì giữ góc
        }
    }

    /// Camera bếp không quét người → camera góc đếm ≥ 3 người sát lưới trong 1,5 s thì sang; tản ra thì về.
    private func countAtNet(_ k: AutoCam, _ at: Int) {
        let dink = (netCount.values.filter { at - $0.ms < 1_500 }.map(\.n).max() ?? 0) >= 3
        if dink { if dinkSince == 0 { dinkSince = at }; dinkOffSince = 0 } else { dinkSince = 0; if dinkOffSince == 0 { dinkOffSince = at } }
        if inKitchen && active != k.id { inKitchen = false }
        if !inKitchen {
            if dink && at - dinkSince >= 1_500 && at >= manualUntil && at - lastCut >= 2_500 && active != k.id { enterKitchen(k, "đấu bếp", at) }
        } else if !dink && at - dinkOffSince >= 700 && at - kitchenAt >= 3_000 { leaveKitchen(at, "hết đấu bếp") }
    }

    private func status(_ s: String) {
        guard s != lastStatus else { return }
        lastStatus = s
        onStatus(s)
    }
}
