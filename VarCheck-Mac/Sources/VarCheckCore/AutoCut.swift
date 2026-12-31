import Foundation

// Quy tắc TỰ CHUYỂN CẢNH, chép từ bản Android (auto/CutRules.kt).

/// Góc giao bóng: đội nào đứng thế giao thì chiếu camera góc ở phía đội NHẬN (xem bóng giao có out không).
final class ServeAngleRule {
    private var streaks: [String: (side: Int, since: Int, last: Int, looks: Int)] = [:]
    /// Lần gần nhất thấy 2 đội đứng thế giao.
    private(set) var stanceMs = Int.min / 2

    /// Sau khi thế giao tan vẫn giữ góc chừng này (bóng bay tới ô nhận) rồi mới cho sang camera bếp.
    static let serveHoldMs = 2_000
    private static let holdMs = 300, looks = 2, gapMs = 1_200

    func reset() { streaks = [:]; stanceMs = Int.min / 2 }

    /// 1 lần nhìn. [formNear] = đội nửa gần đang đứng thế giao? Trả về phía sân của đội đang GIAO khi đã chắc.
    func step(_ now: Int, _ cam: String, nearSide: Int, formNear: Bool?) -> Int? {
        if let f = formNear {
            let side = f ? nearSide : 1 - nearSide
            if var s = streaks[cam], s.side == side, now - s.last <= Self.gapMs {
                s.last = now; s.looks += 1
                if s.looks >= Self.looks { stanceMs = now }
                streaks[cam] = s
            } else { streaks[cam] = (side, now, now, 1) }
        }
        let alive = streaks.values.filter { now - $0.last <= Self.gapMs }
        // 2 camera nói 2 đội khác nhau → chờ
        guard let side = alive.first?.side, alive.allSatisfy({ $0.side == side }) else { return nil }
        return alive.contains { $0.looks >= Self.looks && $0.last - $0.since >= Self.holdMs } ? side : nil
    }
}

/// Vùng mặt sân trên hình camera bếp: 4 điểm (0…1) theo vòng.
public struct KitchenZone: Equatable {
    /// 8 số x,y.
    public let points: [Float]
    private let grown: [(x: Float, y: Float)]

    public static let standard = KitchenZone(points: [0, 1, 1, 1, 0.9, 0.45, 0.1, 0.45])!

    public init?(points p: [Float]) {
        guard p.count == 8, p.allSatisfy(\.isFinite) else { return nil }
        points = p
        let q = (0..<4).map { (x: p[$0 * 2], y: p[$0 * 2 + 1]) }
        // Nới 2 % quanh tâm: điểm kéo sát mép hình vẫn tính người có chân chạm mép dưới hình
        let cx = Float(q.map { Double($0.x) }.reduce(0, +) / 4), cy = Float(q.map { Double($0.y) }.reduce(0, +) / 4)
        grown = q.map { (cx + ($0.x - cx) * 1.04, cy + ($0.y - cy) * 1.04) }
    }
    public static func == (a: KitchenZone, b: KitchenZone) -> Bool { a.points == b.points }

    func contains(_ x: Float, _ y: Float) -> Bool {
        var inside = false, j = grown.count - 1
        for i in grown.indices {
            let a = grown[i], b = grown[j]
            if (a.y > y) != (b.y > y) && x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Người bị mép trái / phải hình cắt còn nửa vẫn tính: xét chỗ đứng lùi vào trong hình.
    func counts(_ p: KitchenRule.P) -> Bool {
        let y = min(p.y, 0.98), cut: Float = 0.02, inward: Float = 0.12
        return contains(p.x, y) || (p.left <= cut && contains(p.x + inward, y)) || (p.right >= 1 - cut && contains(p.x - inward, y))
    }
}

/// Camera bếp: đủ 4 người trong vùng sân → sang ngay; chỉ còn hẳn 3 → về góc cũ. Mất dấu ở mép hình = đã ra (chờ 0,6 s),
/// mất dấu ở giữa hình = bị che (giữ thêm 1,2 s).
final class KitchenRule {
    struct P { let x: Float, left: Float, right: Float, y: Float }

    private(set) var full = false
    private var fullLooks = 0, goneLooks = 0, edgeSince = 0, missSince = 0
    private var lastFour: [P] = []
    private static let need = 4, enterLooks = 2, exitLooks = 2, edge: Float = 0.06, edgeMs = 600, hiddenMs = 1_200

    func reset() { full = false; fullLooks = 0; goneLooks = 0; edgeSince = 0; missSince = 0; lastFour = [] }

    /// [all] = người trong vùng sân, [outside] = người trong hình nhưng ngoài vùng. Trả về: nên hiện camera bếp?
    func step(_ now: Int, _ all: [P], outside: [P] = []) -> Bool {
        func dist(_ a: P, _ b: P) -> Float { abs(a.x - b.x) + abs(a.y - b.y) }
        if all.count >= Self.need {
            goneLooks = 0; edgeSince = 0; missSince = 0; lastFour = all
            if !full { fullLooks += 1; if fullLooks >= Self.enterLooks { full = true } }
            return full
        }
        fullLooks = 0
        guard full else { return false }
        if missSince == 0 { missSince = now }
        // Ghép người còn thấy với lần đủ 4 gần nhất (gần nhất trước) → người không ghép được là người vừa mất dấu
        var pairs: [(p: Int, q: Int, d: Float)] = []
        for p in all.indices { for q in lastFour.indices { pairs.append((p, q, dist(all[p], lastFour[q]))) } }
        var used = Set<Int>(), matched = Set<Int>()
        for k in pairs.sorted(by: { ($0.d, $0.p, $0.q) < ($1.d, $1.p, $1.q) }) where !used.contains(k.p) && !matched.contains(k.q) {
            used.insert(k.p); matched.insert(k.q)
        }
        let left = lastFour.indices.filter { !matched.contains($0) }.map { lastFour[$0] }
        let gone = all.count <= Self.need - 2 || left.contains { q in outside.contains { dist($0, q) < 0.12 } }
        if !left.contains(where: { $0.left <= Self.edge || $0.right >= 1 - Self.edge }) { edgeSince = 0 }
        else if edgeSince == 0 { edgeSince = now }
        goneLooks = gone ? goneLooks + 1 : 0
        lastFour = all + left.prefix(Self.need - all.count)
        if goneLooks >= Self.exitLooks || (edgeSince != 0 && now - edgeSince >= Self.edgeMs) || now - missSince >= Self.hiddenMs {
            full = false; goneLooks = 0; edgeSince = 0; missSince = 0
        }
        return full
    }
}
