import Foundation

// Phần TÍNH ĐIỂM tự động, chép từ bản Android (score/ScoreGame.kt, ScoringEngine.kt, SequenceDecoder.kt).
// Sửa luật ở đây thì sửa cả bên Kotlin, rồi chạy AutoTests (phát lại 12 trận đã ghi) để chắc không tụt.

// MARK: - ScoreState: phần bộ tính điểm cần thêm

extension ScoreState {
    /// Phía sân 0 = nửa trái trên bản đồ sân, 1 = nửa phải.
    func teamOnSide(_ side: Int) -> Int { team(onLeft: side == 0) }
    /// Đầu ván, chưa ai đánh.
    var fresh: Bool { scores == [0, 0] && firstServe }
    /// Đầu trận (0-0-2, chưa ván nào).
    var isStart: Bool { fresh && games == [0, 0] }

    func afterRally(_ winner: Int) -> ScoreState { var s = self; s.rallyWon(winner); return s }
    func nextGame() -> ScoreState { var s = self; s.newGame(); return s }
    func nextMatch() -> ScoreState { var s = self; s.newMatch(); return s }
    func servedBy(_ team: Int) -> ScoreState { var s = self; s.serving = team; return s }

    /// Chuỗi nhận dạng giống hệt `toString()` của bản Kotlin (xem `JavaOrder`).
    var key: String {
        "ScoreState(names=[\(names.joined(separator: ", "))], scores=[\(scores[0]), \(scores[1])], serving=\(serving), server=\(server), " +
        "firstServe=\(firstServe), games=[\(games[0]), \(games[1])], target=\(target), gameWinner=\(gameWinner.map(String.init) ?? "null"), " +
        "team0OnSide0=\(team0OnLeft), bestOf=\(bestOf), sideOutAt=\(sideOutAt))"
    }

    /// JSON trong file .rec (tên trường theo bản Android).
    var recJSON: String {
        let o: [String: Any] = ["names": names, "scores": scores, "serving": serving, "server": server, "firstServe": firstServe,
                                "games": games, "target": target, "gameWinner": gameWinner ?? -1, "team0OnSide0": team0OnLeft,
                                "bestOf": bestOf, "sideOutAt": sideOutAt]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    init?(recJSON: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(recJSON.utf8))) as? [String: Any] else { return nil }
        self.init()
        func pair(_ k: String) -> [Int] { (o[k] as? [Int]).flatMap { $0.count == 2 ? $0 : nil } ?? [0, 0] }
        if let n = o["names"] as? [String], n.count == 2 { names = n }
        scores = pair("scores"); games = pair("games")
        serving = min(1, max(0, o["serving"] as? Int ?? 0))
        server = min(2, max(1, o["server"] as? Int ?? 2))
        firstServe = o["firstServe"] as? Bool ?? true
        target = o["target"] as? Int ?? 11
        gameWinner = (o["gameWinner"] as? Int).flatMap { (0...1).contains($0) ? $0 : nil }
        team0OnLeft = o["team0OnSide0"] as? Bool ?? true
        bestOf = (o["bestOf"] as? Int).flatMap { [1, 3, 5].contains($0) ? $0 : nil } ?? 1
        sideOutAt = max(0, o["sideOutAt"] as? Int ?? 0)
    }
}

/// `String.hashCode()` và thứ tự duyệt của `java.util.HashMap`. Khi 2 diễn biến có điểm phạt bằng nhau, bản Android lấy cái
/// đứng trước trong HashMap → phải duyệt cùng thứ tự thì 2 máy mới ra cùng tỉ số (Dictionary của Swift đổi thứ tự mỗi lần mở app).
enum JavaOrder {
    static func hash(_ s: String) -> Int32 {
        var h: Int32 = 0
        for u in s.utf16 { h = h &* 31 &+ Int32(u) }
        return h
    }

    /// [keys] theo thứ tự thêm vào → thứ tự duyệt (chỉ số trong [keys]).
    static func order(_ keys: [String]) -> [Int] {
        var cap = 16
        while keys.count * 4 > cap * 3 { cap *= 2 }
        let slot = keys.map { k -> Int in
            let h = UInt32(bitPattern: hash(k))
            return Int((h ^ (h >> 16)) & UInt32(cap - 1))
        }
        return keys.indices.sorted { (slot[$0], $0) < (slot[$1], $1) }
    }
}

// MARK: - Lượt giao

/// 1 lượt giao bóng camera thấy.
final class ServeSeen {
    /// Phía sân (0 trái, 1 phải) của đội đang giao.
    let side: Int
    /// Người giao đứng ô phải (nhìn từ đội giao)? nil = không rõ.
    let serverRight: Bool?
    /// Mã người giao theo `PlayerTracker` (kèm mã camera).
    var serverTrack: Int?
    /// Người đội giao đang đứng trong nửa ô giao, người đoán trước đứng trước.
    var inBox: [Int] = []
    var partnerTrack: Int?
    /// Màu áo (+ quần, chiều cao) gần đây của từng người đội giao.
    var looks: [Int: [Float]] = [:]
    /// Người giao xác định bằng cú vung / bóng trong tay (chắc chắn).
    var swing = false
    /// Từ lượt giao trước tới giờ đã thấy 2 đội cùng đánh.
    var playedBefore = false
    /// Có thể là lúc 2 người còn đổi chỗ, chưa giao.
    var suspect = false

    init(side: Int, serverRight: Bool?) { self.side = side; self.serverRight = serverRight }
}

// MARK: - Luật so 2 lượt giao liền nhau

/// So 2 lượt giao liền nhau. `ScoringEngine` chỉ dùng khi ván / trận vừa xong; giữa ván đã có `SequenceDecoder`.
enum ServeRules {
    enum Result {
        /// [notice] = ván / trận mới, [guess] = không chắc, tự chọn khả năng hợp lý nhất.
        case sure(ScoreState, String, notice: Bool = false, guess: Bool = false)
        case same(String)
    }

    static func next(_ s: ScoreState, prev: ServeSeen?, now: ServeSeen) -> Result {
        if s.matchWinner != nil {
            let m = s.nextMatch()
            return .sure(m.servedBy(m.teamOnSide(now.side)), "Trận mới", notice: true)
        }
        if s.gameWinner != nil {
            let g = s.nextGame()
            return .sure(g.servedBy(g.teamOnSide(now.side)), "Ván \(s.games[0] + s.games[1] + 1)", notice: true)
        }
        let team = s.teamOnSide(now.side)
        let name = s.names[team]
        if s.fresh && prev == nil {
            return team == s.serving ? .same("\(name) giao đầu — \(s.call)") : .sure(s.servedBy(team), "\(name) giao trước")
        }
        let win = s.afterRally(s.serving)
        let lose = s.afterRally(s.receiving)
        if team != s.serving {
            let missed = lose.serving != team
            let so = missed ? lose.afterRally(lose.receiving) : lose
            // Người giao 1 sau đổi giao luôn ở ô phải; thấy ô trái → đã thắng 1 pha bị sót
            if now.serverRight == false {
                let fixed = so.afterRally(team)
                if fixed.serving == team && !fixed.serverOnRight {
                    return .sure(fixed, "đổi giao → \(name), người giao ô trái → đã thắng 1 pha (sót) → +1", guess: true)
                }
            }
            return .sure(so, "đổi giao → \(name)" + (missed ? " (sót 1 pha: người giao 2 cũng mất)" : ""), guess: missed)
        }
        guard let prev, s.teamOnSide(prev.side) == team else {
            // Chưa có lượt trước để so → so với ô mà bảng điểm nói người giao phải đứng
            guard let box = now.serverRight else { return .same("chưa có lượt giao trước để so — giữ \(s.call)") }
            if box == s.serverOnRight { return .same("đúng ô theo bảng điểm — giữ \(s.call)") }
            if (s.server == 2 || s.firstServe) && win.serving == team && win.serverOnRight == box {
                return .sure(win, "+1 \(name) (người giao đổi ô so với bảng điểm)")
            }
            return .same("chưa có lượt giao trước để so — giữ \(s.call)")
        }
        // Người giao lượt trước giờ ở ô bên kia → +1; người khác giao → người giao 2; vẫn người đó, ô cũ → giao lại
        let ps = prev.serverTrack
        let boxChanged = prev.serverRight != nil && now.serverRight != nil && prev.serverRight != now.serverRight
        let prevServerInBox = ps != nil && now.inBox.contains(ps!) && (now.inBox.count == 1 || now.serverTrack == ps || !boxChanged)
        if prevServerInBox { now.serverTrack = ps }
        else if ps != nil, let o = now.inBox.first(where: { $0 != ps }) { now.serverTrack = o }
        let why = "người giao trước \(prevServerInBox ? "đang ở ô giao" : "không ở ô giao"), ô giao \(boxChanged ? "đã đổi" : "như cũ")"
        if ps == nil || now.serverRight == nil || prev.serverRight == nil { return .same("không rõ người giao — giữ \(s.call)") }
        if prevServerInBox { return boxChanged ? .sure(win, "+1 \(name) (\(why))") : .same("giao lại — giữ \(s.call) (\(why))") }
        if lose.serving == team { return .sure(lose, "\(name): người giao 2 (\(why))") }
        // Đã là người giao 2 mà "đồng đội" giao đúng ô sau khi thắng 1 pha → cùng người giao, app nhận nhầm người
        if boxChanged && now.serverRight == win.serverOnRight && now.serverRight != s.serverOnRight {
            return .sure(win, "+1 \(name) (người giao 2 sang ô kia — đúng ô sau khi thắng điểm)")
        }
        return .same("đồng đội giao nhưng đã là người giao 2 — giữ \(s.call) (\(why))")
    }
}

// MARK: - Tính theo cả chuỗi lượt giao

/// Tính tỉ số theo CẢ CHUỖI lượt giao từ mốc (bắt đầu / sửa tay / đầu ván): thử mọi diễn biến (0–3 pha giữa 2 lượt giao thấy),
/// mỗi điều trái bằng chứng tốn "điểm phạt", chọn tổng phạt nhỏ nhất → 1 lượt nhìn nhầm được các lượt sau sửa lại.
///
/// Mỗi đội có 1 người đứng ô PHẢI khi điểm đội chẵn ("người E"), người kia ô phải khi điểm lẻ.
final class SequenceDecoder {
    struct Obs {
        var atMs: Int, side: Int, box: Bool?
        /// Mã người có thể là người giao; phần tử đầu = người đoán.
        var cands: [Int]
        var swing: Bool, playedBefore: Bool
        var partner: Int? = nil
        var looks: [Int: [Float]] = [:]
        var suspect = false
    }
    struct Res { let state: ScoreState, note: String, cost: Float, serverIsE: Bool? }

    /// Vai của 1 mã người: đội, có phải "người E", lượt giao gần nhất thấy mã này.
    private struct Role { let team: Int, e: Bool, last: Int }
    /// Màu đã nhớ của 1 đội: người E, người kia.
    private struct Look { let e: [Float], o: [Float] }
    private struct Hyp {
        var state: ScoreState, cost: Float, roles: [Int: Role], lastMs: Int, note: String
        var looks: [Int: Look] = [:]
        var serverIsE: Bool?
        var rolesKey: String {
            roles.sorted { $0.key < $1.key }.map { "\($0.key)=Role(team=\($0.value.team), e=\($0.value.e), last=\($0.value.last))" }.joined(separator: ", ")
        }
    }

    private var hyps: [Hyp] = []
    /// Giả thuyết trước lượt vừa thêm + lượt đó (gộp 2 lượt báo cùng lúc).
    private var beforeLast: [Hyp]?
    private var lastObs: Obs?
    private(set) var size = 0

    func reset(_ s: ScoreState, atMs: Int) {
        size = 0; beforeLast = nil; lastObs = nil
        hyps = [Hyp(state: s, cost: 0, roles: [:], lastMs: atMs, note: "")]
        if s.fresh { hyps.append(Hyp(state: s.servedBy(s.receiving), cost: Self.freshSwap, roles: [:], lastMs: atMs, note: "")) }
    }

    /// Thêm 1 lượt giao, trả về diễn biến hợp lý nhất. nil = chưa `reset`.
    func add(_ o0: Obs) -> Res? {
        guard !hyps.isEmpty else { return nil }
        var ob = o0
        if let lo = lastObs, let b = beforeLast, o0.side == lo.side, o0.atMs == lo.atMs {
            if lo.swing && !o0.swing { ob = lo; ob.suspect = false }
            hyps = b; size -= 1
        }
        beforeLast = hyps; lastObs = ob
        let i = size; size += 1

        var next: [Hyp] = [], keys: [String] = [], at: [String: Int] = [:]
        func put(_ id: String, _ h: Hyp) {
            if let k = at[id] { if h.cost < next[k].cost { next[k] = h } }
            else { at[id] = next.count; keys.append(id); next.append(h) }
        }
        for h in hyps {
            // Lượt "giao" nhìn nhầm → bỏ qua hẳn
            var sk = h
            sk.cost = h.cost + (ob.suspect ? Self.outlierSuspect : ob.swing ? Self.outlier : Self.outlierNoSwing)
            sk.note = "bỏ qua lượt này (nhìn nhầm)"
            put(h.state.key + h.rolesKey, sk)
        }
        for h in hyps { for k in 0...3 { for (st, path) in Self.after(h.state, k) {
            var c = h.cost + Self.rallyCost(k, ob.atMs - h.lastMs, i == 0 && ob.playedBefore)
            let team = st.teamOnSide(ob.side)
            if team != st.serving { c += Self.wrongTeam }
            if let b = ob.box, b != st.serverOnRight { c += Self.wrongBox }
            let isE = st.serverOnRight == (st.scores[st.serving] % 2 == 0)
            var n = Hyp(state: st, cost: 0, roles: h.roles, lastMs: ob.atMs, note: path, looks: h.looks, serverIsE: nil)
            if !ob.cands.isEmpty && team == st.serving {
                let w = ob.swing ? Self.idSwing : ob.cands.count == 1 ? Self.idSingle : Self.idAmbig
                // Màu áo + quần (đã nhớ theo giả thuyết này) chắc hơn mã người; 2 người mặc giống nhau thì dùng mã
                let lk = h.looks[team].flatMap { Self.lookDist($0.e, $0.o) >= Self.lookPair ? $0 : nil }
                func idCost(_ key: Int) -> Float {
                    if let lk, let my = ob.looks[key] {
                        let d = Self.lookDist(my, lk.e) - Self.lookDist(my, lk.o)
                        let against = isE ? d : -d
                        return against <= 0 ? 0 : Self.lookW * min(1, against / Self.lookScale)
                    }
                    if let r = h.roles[key] { return r.team != team ? Self.wrongTeamKey : r.e != isE ? w : 0 }
                    // Mã mới mà gần đây đã có mã khác giữ vai này → phạt nhẹ
                    let taken = h.roles.contains { $0.key != key && $0.value.team == team && $0.value.e == isE && i - $0.value.last <= Self.recent }
                    return taken ? w * Self.newKey : 0
                }
                var best = 0, bestCost = idCost(ob.cands[0])
                for j in ob.cands.indices.dropFirst() {
                    let v = Self.altPick + idCost(ob.cands[j])
                    if v < bestCost { best = j; bestCost = v }
                }
                let key = ob.cands[best]
                c += bestCost
                n.roles[key] = Role(team: team, e: h.roles[key]?.e ?? isE, last: i)
                n.serverIsE = isE
                let mate = (ob.cands + [ob.partner].compactMap { $0 }).first { $0 != key && ob.looks[$0] != nil }
                if let ms = ob.looks[key], let pm = mate.flatMap({ ob.looks[$0] }) {
                    let e = isE ? ms : pm, o = isE ? pm : ms
                    n.looks[team] = h.looks[team].map { Look(e: Self.mix($0.e, e), o: Self.mix($0.o, o)) } ?? Look(e: e, o: o)
                }
            }
            n.cost = c
            put(st.key + n.rolesKey + "[\(n.looks.keys.sorted().map(String.init).joined(separator: ", "))]", n)
        } } }
        let ord = JavaOrder.order(keys)
        hyps = ord.enumerated().sorted { (next[$0.element].cost, $0.offset) < (next[$1.element].cost, $1.offset) }
            .prefix(Self.beam).map { next[$0.element] }
        let b = hyps[0]
        return Res(state: b.state, note: b.note, cost: b.cost, serverIsE: b.serverIsE)
    }

    /// Các tỉ số sau đúng k pha. Dừng khi hết ván.
    private static func after(_ s: ScoreState, _ k: Int) -> [(ScoreState, String)] {
        var cur = [(s, "")]
        for _ in 0..<k {
            cur = cur.flatMap { (st, p) in
                st.gameWinner != nil ? [] : [(st.afterRally(st.serving), p + "+"), (st.afterRally(st.receiving), p + "−")]
            }
        }
        return cur.map { (st, p) in
            switch p {
            case "": return (st, "giao lại")
            case "+": return (st, "đội giao thắng")
            case "−": return (st, "đội giao thua")
            default: return (st, "sót \(p.count - 1) pha (\(p))")
            }
        }
    }

    private static func mix(_ o: [Float], _ n: [Float]) -> [Float] { zip(o, n).map { $0 * 0.85 + $1 * 0.15 } }

    /// Khác nhau về màu áo (+ quần, + chiều cao nếu cả 2 có).
    private static func lookDist(_ a: [Float], _ b: [Float]) -> Float {
        let n = a.count >= 6 && b.count >= 6 ? 6 : 3
        var s = 0.0
        for i in 0..<n { let d = a[i] - b[i]; s += Double(d * d) }
        if a.count >= 7 && b.count >= 7 { let d = (a[6] - b[6]) * heightW; s += Double(d * d) }
        return Float(s.squareRoot())
    }

    private static func rallyCost(_ k: Int, _ dtMs: Int, _ played: Bool) -> Float {
        switch k {
        case 0: return (dtMs < 12_000 ? redoFast : redoSlow) + (played ? 2 : 0)
        case 1: return 0
        case 2: return miss1
        default: return miss1 * 2.2
        }
    }

    // Mức phạt: chỉnh trên các trận đã ghi (bản Android), không đổi riêng ở đây.
    private static let beam = 80, recent = 6
    private static let freshSwap: Float = 1, wrongTeam: Float = 6, wrongBox: Float = 3
    private static let idSwing: Float = 1.5, idSingle: Float = 0.4, idAmbig: Float = 0.2
    private static let altPick: Float = 0.3, wrongTeamKey: Float = 3, newKey: Float = 0.7
    private static let redoFast: Float = 0.2, redoSlow: Float = 0.6, miss1: Float = 2
    private static let outlier: Float = 1.5, outlierNoSwing: Float = 1.1, outlierSuspect: Float = 0.3
    private static let lookW: Float = 2, lookScale: Float = 80, lookPair: Float = 100, heightW: Float = 45
}

// MARK: - Bộ tính điểm

/// Từ lượt giao camera thấy → tỉ số mới. Không tự đọc giờ: giờ truyền vào từng hàm.
final class ScoringEngine {
    var score = ScoreState()
    /// Tỉ số mới do AI + lý do.
    var onApply: (ScoreState, String) -> Void = { _, _ in }
    /// Dòng nhật ký AI cho người dùng.
    var onEvent: (String) -> Void = { _ in }
    /// Dòng gỡ lỗi.
    var onLog: (String) -> Void = { _ in }

    private var lastServe: ServeSeen?
    private var flip: (atMs: Int, side: Int, before: ScoreState, after: ScoreState)?
    private let decoder = SequenceDecoder()
    private var needsAnchor = true
    private static let flipMs = 5_000

    /// Người dùng sửa tay tỉ số / bật lại AI → lượt giao cũ không còn dùng để so.
    func manualReset() { lastServe = nil; flip = nil; needsAnchor = true }

    private func set(_ n: ScoreState, _ why: String) {
        guard n != score else { return }
        score = n
        onApply(n, why)
    }

    private func seenText(_ v: ServeSeen) -> String {
        "👀 thấy \(score.names[score.teamOnSide(v.side)]) vào thế giao (ô \(v.serverRight.map { $0 ? "phải" : "trái" } ?? "?"))" + (v.swing ? " — thấy cú vung" : "")
    }

    /// 1 lượt giao camera thấy.
    func onServe(_ seen: ServeSeen, nowMs: Int) {
        // Vừa đổi giao cho 1 đội mà < 5 s đội cũ lại vào thế giao → lần đổi giao đó là nhầm
        if let f = flip {
            flip = nil
            if nowMs - f.atMs < Self.flipMs && seen.side != f.side && score == f.after {
                set(f.before, "đổi giao vừa rồi là nhầm")
                onEvent("↶ \(f.after.names[f.after.serving]) chưa giao thật (đội kia vào thế giao ngay) → bỏ đổi giao, tính lại")
                lastServe = nil
            }
        }
        if score.gameWinner == nil && score.matchWinner == nil { bySequence(seen, nowMs) } else { newGame(seen, nowMs) }
        lastServe = seen
    }

    private func bySequence(_ seen: ServeSeen, _ now: Int) {
        guard let st = seen.serverTrack else { return }
        if needsAnchor { decoder.reset(score, atMs: now); needsAnchor = false }
        onEvent(seenText(seen))
        let cands = seen.swing || seen.inBox.count <= 1 ? [st] : [st] + seen.inBox.filter { $0 != st }
        guard let r = decoder.add(.init(atMs: now, side: seen.side, box: seen.serverRight, cands: cands, swing: seen.swing,
                                        playedBefore: seen.playedBefore, partner: seen.partnerTrack, looks: seen.looks,
                                        suspect: seen.suspect)) else { return }
        let n = r.state
        // Tên đội "A / B": B đứng ô 1 khi điểm đội chẵn (người E)
        let who = r.serverIsE.flatMap { e in n.players(n.serving).map { $0[e ? 1 : 0] } }
        onLog("cả chuỗi (\(decoder.size) lượt giao): \(n.call)\(who.map { ", \($0) giao" } ?? ""), \(r.note), phạt \(String(format: "%.1f", r.cost))")
        guard n != score else { onEvent("↺ giữ \(n.call) (\(r.note))"); return }
        let b = score
        set(n, "theo cả chuỗi: \(r.note)")
        if n.serving != b.serving || n.scores != b.scores || n.server != b.server {
            onEvent("🧮 cả chuỗi \(decoder.size) lượt giao → \(n.call)\(who.map { " — \($0) giao" } ?? "") (\(r.note))")
        }
    }

    /// Ván / trận vừa xong → lượt giao này mở ván / trận mới.
    private func newGame(_ seen: ServeSeen, _ now: Int) {
        let before = score
        onEvent(seenText(seen))
        guard case .sure(let n, let why, _, _) = ServeRules.next(score, prev: lastServe, now: seen) else { return }
        set(n, why)
        if let box = seen.serverRight, box != n.serverOnRight {
            onEvent("⚠ người giao đứng ô \(box ? "phải" : "trái"), theo luật phải ở ô \(n.serverOnRight ? "phải" : "trái") — có thể sót 1 pha, kiểm tra lại")
        }
        // Ván mới → đếm lại chuỗi từ 0-0. (Bản Android 3.2x chỉ làm khi sang TRẬN mới: ván 2 của trận 3 ván bị kéo về tỉ số ván 1.)
        needsAnchor = true
        if score.serving != before.serving { flip = (now, seen.side, before, score) }
    }

    /// Ra lưới bắt tay / rời sân: đội giao đang ở điểm ván → họ thắng điểm ván.
    func onNetMeet() {
        guard score.gameWinner == nil, score.matchWinner == nil else { return }
        let w = score.afterRally(score.serving)
        guard w.gameWinner != nil else { onLog("gặp nhau ở lưới nhưng chưa phải điểm ván — bỏ qua"); return }
        set(w, "ra lưới bắt tay / rời sân → hết ván")
        onEvent("🏁 hết ván (ra lưới bắt tay / rời sân) → \(score.names[score.serving]) thắng điểm ván → \(w.call)")
        manualReset()
    }
}
