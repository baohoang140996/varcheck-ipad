import Foundation

// Từ danh sách người trên sân (1 camera) → lượt giao bóng. Chép từ bản Android: auto/CourtMap.kt, PlayerTracker.kt, ServeJudge.kt,
// CourtScorer.kt, CamFusion.kt (lý do từng ngưỡng, kèm trận đã sai, ghi ở đó). Số ở đây chỉnh trên các trận đã ghi: đổi thì phải
// chạy lại AutoTests.

/// Khoảng cách, tính bằng Double rồi làm tròn về Float như `hypot(Float, Float)` của Kotlin.
func autoHypot(_ a: Float, _ b: Float) -> Float { Float(hypot(Double(a), Double(b))) }

// MARK: - Sân

/// Sân nhìn từ 1 camera: đổi điểm trên hình (0…1) ↔ toạ độ sân (ft): x 0…20 ngang, y 0…44 dọc (0 = cuối sân gần camera, 22 = lưới).
public struct AutoCourt: Equatable {
    static let width: Float = 20, length: Float = 44, net: Float = 22

    /// 8 số: x,y của góc gần-trái, gần-phải, xa-trái, xa-phải.
    public let corners: [Float]
    private let toCourt: [Double], toImage: [Double]

    /// nil nếu không đủ 8 số hoặc 4 góc không tạo thành sân.
    public init?(corners c: [Float]) {
        guard c.count == 8, c.allSatisfy(\.isFinite) else { return nil }
        let p = (0..<4).map { (Double(c[$0 * 2]), Double(c[$0 * 2 + 1])) }
        // Hình vuông đơn vị → 4 góc trên hình (Heckbert). Thứ tự vòng: p0, p1, p3, p2
        let (a, b, d, e) = (p[0], p[1], p[3], p[2])
        let sx = a.0 - b.0 + d.0 - e.0, sy = a.1 - b.1 + d.1 - e.1
        let dx1 = b.0 - d.0, dx2 = e.0 - d.0, dy1 = b.1 - d.1, dy2 = e.1 - d.1
        let det = dx1 * dy2 - dx2 * dy1
        guard abs(det) > 1e-9 else { return nil }
        let g = (sx * dy2 - dx2 * sy) / det, h = (dx1 * sy - sx * dy1) / det
        let m = [b.0 - a.0 + g * b.0, e.0 - a.0 + h * e.0, a.0, b.1 - a.1 + g * b.1, e.1 - a.1 + h * e.1, a.1, g, h, 1]
        let w = Double(AutoCourt.width), l = Double(AutoCourt.length)
        let img = [m[0] / w, m[1] / l, m[2], m[3] / w, m[4] / l, m[5], m[6] / w, m[7] / l, m[8]]
        let inv = [img[4] * img[8] - img[5] * img[7], img[2] * img[7] - img[1] * img[8], img[1] * img[5] - img[2] * img[4],
                   img[5] * img[6] - img[3] * img[8], img[0] * img[8] - img[2] * img[6], img[2] * img[3] - img[0] * img[5],
                   img[3] * img[7] - img[4] * img[6], img[1] * img[6] - img[0] * img[7], img[0] * img[4] - img[1] * img[3]]
        let k = img[0] * inv[0] + img[1] * inv[3] + img[2] * inv[6]
        guard abs(k) > 1e-12 else { return nil }
        corners = c; toImage = img; toCourt = inv
    }

    private static func map(_ m: [Double], _ x: Float, _ y: Float) -> (x: Float, y: Float) {
        let u = Double(x), v = Double(y), w = m[6] * u + m[7] * v + m[8]
        let k = w == 0 ? 0 : 1 / w
        return (Float((m[0] * u + m[1] * v + m[2]) * k), Float((m[3] * u + m[4] * v + m[5]) * k))
    }
    func court(_ u: Float, _ v: Float) -> (x: Float, y: Float) { Self.map(toCourt, u, v) }
    public func image(_ x: Float, _ y: Float) -> (x: Float, y: Float) { Self.map(toImage, x, y) }

    /// Camera đặt chéo góc sân: vạch cuối sân gần nằm xiên trên hình (> ~11°).
    public var isCorner: Bool { Self.isCorner(corners[0], corners[1], corners[2], corners[3]) }
    static func isCorner(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) -> Bool { abs(y2 - y1) * 9 > 0.2 * abs(x2 - x1) * 16 }
}

// MARK: - Theo dõi 4 người

/// Theo dõi liên tục 4 VĐV trên toạ độ sân của 1 camera. Số 0, 1 = 2 người nửa gần; 2, 3 = nửa xa.
final class PlayerTracker {
    struct Det { let x: Float, y: Float, sig: [Float]? }

    final class Track {
        let id: Int
        var x: Float, y: Float, seenMs: Int
        var sig: [Float]?, recentSig: [Float]?
        var hist: [(ms: Int, x: Float, y: Float)]
        /// Tăng mỗi lần bị nối sang người khác.
        var epoch = 0
        /// Lúc bắt đầu đứng ngoài biên dọc (0 = trong sân).
        var offSince = 0
        init(_ id: Int, _ p: Det, _ now: Int) {
            self.id = id; x = p.x; y = p.y; seenMs = now; sig = p.sig; recentSig = p.sig; hist = [(now, p.x, p.y)]
        }
        func jump(to p: Det, _ now: Int) {
            x = p.x; y = p.y; seenMs = now; offSince = 0; epoch += 1
            sig = p.sig; recentSig = p.sig; hist = [(now, p.x, p.y)]
        }
    }

    private static let W = AutoCourt.width, L = AutoCourt.length, NET = AutoCourt.net
    private static let miss: Float = 12, lostMs = 6_000, reacquireMs = 1_500, crossFt: Float = 6
    /// Màu lệch hơn chừng này = người khác (đi ngang sân) / đắt thêm khi ghép; màu phải khớp hơn chừng này mới đổi tên.
    private static let passerColor: Float = 110, strangerColor: Float = 150, swapMargin: Float = 40

    private(set) var tracks = [Track?](repeating: nil, count: 4)
    /// Camera đặt chéo góc sân → nới cho nửa xa (nhìn rất xiên).
    var corner = false
    /// Số lần bỏ qua người lạ đi ngang sân.
    private(set) var passerSkips = 0

    private var oldSig = [[Float]?](repeating: nil, count: 4)
    /// Màu áo "gốc", chỉ cập nhật lúc chắc chắn ai là ai.
    private var anchor = [[Float]?](repeating: nil, count: 4)
    /// Nửa sân (0 gần, 1 xa) có 2 người vừa chạy sát nhau → chờ đứng yên để so màu.
    private var crossed = [false, false], badLooks = [0, 0]
    private var lastFree: [Det?] = [nil, nil], colorSwitch = [0, 0]

    /// Mã người kèm "đời".
    func key(_ id: Int) -> Int { (tracks[id]?.epoch ?? 0) * 10 + id }
    /// Đủ 4 người mới thấy trong [ms].
    func full(_ now: Int, within ms: Int) -> Bool { tracks.allSatisfy { $0.map { now - $0.seenMs < ms } ?? false } }

    func update(_ now: Int, _ dets: [Det]) {
        let W = Self.W, L = Self.L, NET = Self.NET
        half(now, dets.filter { $0.y < NET + 1 && $0.y > -14 && (-9...W + 9).contains($0.x) }, 0)
        half(now, dets.filter { $0.y >= NET - 1 && $0.y < L + 14 && (-9...W + (corner ? 7 : 9)).contains($0.x) }, 1)
    }

    private func half(_ now: Int, _ cand: [Det], _ h: Int) {
        let L = Self.L, NET = Self.NET, base = h * 2, near = h == 0
        if let a = tracks[base], let b = tracks[base + 1], now - max(a.seenMs, b.seenMs) > Self.lostMs {
            oldSig[base] = a.sig; oldSig[base + 1] = b.sig
            tracks[base] = nil; tracks[base + 1] = nil
        }
        guard let a = tracks[base], let b = tracks[base + 1] else { start(now, cand, h); return }
        let ts = [a, b]
        // Thử mọi cách ghép, lấy tổng chi phí nhỏ nhất
        var best = Float.greatestFiniteMagnitude, pick = [-1, -1]
        for i in -1..<cand.count { for j in -1..<cand.count where i < 0 || i != j {
            let c = cost(now, a, cand, i) + cost(now, b, cand, j)
            if c < best { best = c; pick = [i, j] }
        } }
        for k in 0...1 where pick[k] >= 0 {
            let t = ts[k], p = cand[pick[k]]
            t.x = p.x; t.y = p.y; t.seenMs = now
            if let s = p.sig {
                t.sig = t.sig.map { Self.blend($0, s, 0.15) } ?? s
                t.recentSig = t.recentSig.map { Self.blend($0, s, 0.5) } ?? s
            }
            t.hist.append((now, p.x, p.y))
            while t.hist.count > 2 && now - t.hist[0].ms > 3_000 { t.hist.removeFirst() }
        }
        for t in ts { if inSide(t.x) { t.offSince = 0 } else if t.offSince == 0 { t.offSince = now } }
        // Người trong sân mà không ai nhận: track kẹt ngoài biên / mất dấu / bám nhầm người thì chuyển sang người đó
        let free = cand.indices.filter { i in
            !pick.contains(i) && inSide(cand[i].x) &&
                (near ? (-10...NET).contains(cand[i].y) : (NET...L + (corner ? 14 : 10)).contains(cand[i].y))
        }
        if free.count == 1 {
            let p = cand[free[0]]
            let stable = lastFree[h].map { autoHypot($0.x - p.x, $0.y - p.y) < 4 } ?? false
            lastFree[h] = p
            let stuck = ts.filter { ($0.offSince > 0 && now - $0.offSince >= Self.reacquireMs) || now - $0.seenMs >= Self.reacquireMs }
                .max { stuckFor($0, now) < stuckFor($1, now) }
            let passer = stuck.map { looksLikeOther($0, p) } ?? false
            if passer { passerSkips += 1 }
            if stable, let t = stuck, !passer {
                t.jump(to: p, now)
                lastFree[h] = nil
                crossed[h] = true
            } else if stable, let ps = p.sig {
                // Bám nhầm: người thừa khớp màu gốc hơn hẳn người đang bám, ≥ 3 lần nhìn liền
                let wrong = (0...1).compactMap { k -> (Track, Float)? in
                    guard let an = anchor[ts[k].id], pick[k] >= 0, let cur = cand[pick[k]].sig else { return nil }
                    let dCur = Self.colorDist(an, cur), dExt = Self.colorDist(an, ps)
                    return dExt + 60 < dCur && dExt < 70 ? (ts[k], dCur - dExt) : nil
                }.max { $0.1 < $1.1 }
                if let (t, _) = wrong {
                    colorSwitch[h] += 1
                    if colorSwitch[h] >= 3 { t.jump(to: p, now); lastFree[h] = nil; colorSwitch[h] = 0 }
                } else { colorSwitch[h] = 0 }
            } else { colorSwitch[h] = 0 }
        } else { lastFree[h] = nil }
        resolveCross(now, h)
    }

    private func stuckFor(_ t: Track, _ now: Int) -> Int { max(t.offSince > 0 ? now - t.offSince : 0, now - t.seenMs) }

    /// Bắt đầu theo dõi: đúng 2 người trong sân ở nửa này (3–4 người thì chọn theo màu áo đã nhớ).
    private func start(_ now: Int, _ cand: [Det], _ h: Int) {
        let base = h * 2
        let inside = cand.filter { (-3...Self.W + 3).contains($0.x) && (h == 0 ? (-10...Self.NET) : (Self.NET...Self.L + 10)).contains($0.y) }
        let o0 = oldSig[base], o1 = oldSig[base + 1]
        var chosen = inside
        if inside.count != 2 {
            guard (3...4).contains(inside.count), let o0, let o1 else { return }
            var best = Float.greatestFiniteMagnitude
            for p in inside.indices { for q in inside.indices where p != q {
                guard let sp = inside[p].sig, let sq = inside[q].sig else { continue }
                let c = Self.colorDist(o0, sp) + Self.colorDist(o1, sq)
                if c < best { best = c; chosen = [inside[p], inside[q]] }
            } }
            guard best < 2 * Self.passerColor * 0.6 else { return }
        }
        var swap = false
        if let o0, let o1, let s0 = chosen[0].sig, let s1 = chosen[1].sig {
            swap = Self.colorDist(o0, s1) + Self.colorDist(o1, s0) < Self.colorDist(o0, s0) + Self.colorDist(o1, s1)
        }
        for (i, p) in chosen.enumerated() {
            let id = base + (swap ? 1 - i : i)
            tracks[id] = Track(id, p, now)
            anchor[id] = p.sig
        }
        crossed[h] = false
    }

    /// 2 người cùng đội chạy sát nhau rồi tách ra: đứng yên, cách xa thì so màu áo với màu gốc, nhầm tên thì đổi lại.
    private func resolveCross(_ now: Int, _ h: Int) {
        guard let a = tracks[h * 2], let b = tracks[h * 2 + 1] else { return }
        let fresh = now - a.seenMs < 400 && now - b.seenMs < 400
        let dist = autoHypot(a.x - b.x, a.y - b.y)
        if fresh && dist < Self.crossFt { crossed[h] = true; return }
        let still = (moved(a, now) ?? 99) < 1.5 && (moved(b, now) ?? 99) < 1.5
        guard fresh, dist >= 6, still else { return }
        let was = crossed[h]
        crossed[h] = false
        guard let sa = a.recentSig, let sb = b.recentSig, let ka = anchor[a.id], let kb = anchor[b.id] else { badLooks[h] = 0; return }
        let straight = Self.colorDist(sa, ka) + Self.colorDist(sb, kb)
        let swapped = Self.colorDist(sa, kb) + Self.colorDist(sb, ka)
        let wrong = swapped + Self.swapMargin < straight && swapped < straight * 0.7
        badLooks[h] = wrong ? badLooks[h] + 1 : 0
        if wrong && (was || badLooks[h] >= 3) {
            badLooks[h] = 0
            (a.x, b.x) = (b.x, a.x); (a.y, b.y) = (b.y, a.y)
            (a.sig, b.sig) = (b.sig, a.sig); (a.recentSig, b.recentSig) = (b.recentSig, a.recentSig)
            (a.hist, b.hist) = (b.hist, a.hist); (a.seenMs, b.seenMs) = (b.seenMs, a.seenMs); (a.offSince, b.offSince) = (b.offSince, a.offSince)
            return
        }
        if straight + Self.swapMargin / 2 < swapped {
            anchor[a.id] = (0..<3).map { ka[$0] * 0.8 + sa[$0] * 0.2 }
            anchor[b.id] = (0..<3).map { kb[$0] * 0.8 + sb[$0] * 0.2 }
        }
    }

    private func looksLikeOther(_ t: Track, _ p: Det) -> Bool {
        guard let an = anchor[t.id] ?? oldSig[t.id], let s = p.sig else { return false }
        return Self.colorDist(an, s) > Self.passerColor
    }

    private func inSide(_ x: Float) -> Bool { (-3...Self.W + 3).contains(x) }

    /// Chi phí ghép với người [i] (−1 = không ghép).
    private func cost(_ now: Int, _ t: Track, _ cand: [Det], _ i: Int) -> Float {
        if i < 0 { return Self.miss }
        let p = cand[i]
        let dt = Float(max(1, now - t.seenMs)) / 1000
        let d = autoHypot(p.x - t.x, p.y - t.y)
        let gate = min(30, 4 + 20 * dt) // chạy nhanh ~20 ft/s
        if d > gate { return Self.miss * 2 }
        var cd: Float = 40, stranger: Float = 0
        if let s = p.sig, let o = t.sig { cd = Self.colorDist(s, o); stranger = max(0, cd - Self.strangerColor) * 0.1 }
        return d / gate * 8 + cd * 0.03 + stranger
    }

    /// Dịch bao nhiêu ft so với chỗ cách ≥ 0,3 s trước (nil = chưa đủ lịch sử).
    func moved(_ t: Track, _ now: Int) -> Float? {
        guard let old = t.hist.last(where: { now - $0.ms >= 300 }) else { return nil }
        return autoHypot(t.x - old.x, (t.y - old.y) * (corner && t.id >= 2 ? 0.4 : 1))
    }

    static func blend(_ o: [Float], _ s: [Float], _ k: Float) -> [Float] {
        var r = o.count >= s.count ? o : s
        for i in 0..<min(o.count, s.count) { r[i] = o[i] * (1 - k) + s[i] * k }
        return r
    }

    static func colorDist(_ a: [Float], _ b: [Float]) -> Float {
        var s = 0.0
        for i in 0..<3 { s += Double((a[i] - b[i]) * (a[i] - b[i])) }
        return Float(s.squareRoot())
    }
}

// MARK: - Thế giao bóng

/// Nhận ra thế giao bóng từ 4 người đang theo dõi: đội giao 2 người ở cuối sân, đội nhận 1 người đứng trước + 1 người cuối sân,
/// ai cũng đứng yên ≥ 0,3 s. Thế giao phải tan (đánh) rồi hiện lại mới là lượt kế tiếp.
final class ServeJudge {
    struct Serve {
        let atMs: Int
        /// Đội nửa gần camera giao?
        let near: Bool
        let server: Int, partner: Int
        let serverRight: Bool
        /// Người đội giao đang đứng trong nửa ô giao.
        let inBox: [Int]
    }
    struct Out { var serve: Serve?, rallyStarted = false, formNear: Bool?, formRight: Bool? = nil }

    var corner = false
    /// Thế giao thấy ở lần nhìn gần nhất có thế giao.
    private(set) var latest: Serve?

    private enum St { case wait, served, rally }
    private var st = St.wait
    private var candKey: String?, candSince = 0, candLooks = 0, badSince = 0
    private var last: Serve?

    private static let holdMs = 300, freshMs = 2_500, recvFreshMs = 700
    private static let stillFt: Float = 3, behindFt: Float = 1.5, deepFt: Float = 5

    func reset() { st = .wait; candKey = nil; last = nil; badSince = 0 }

    func update(_ now: Int, _ tr: PlayerTracker) -> Out {
        guard let f = formation(now, tr) else {
            if badSince == 0 { badSince = now }
            // Hụt 1–2 lần nhìn thì thôi; mất ≥ 0,6 s (camera góc 0,9 s) sau lúc giao = đang đánh
            if now - badSince >= (corner ? 900 : 600) {
                candKey = nil
                if st == .served { st = .rally; return Out(rallyStarted: true) }
            }
            return Out()
        }
        badSince = 0
        latest = f
        let key = "\(f.near)/\(f.serverRight)/\(f.inBox.count)"
        if key != candKey { candKey = key; candSince = now; candLooks = 0 }
        candLooks += 1
        guard now - candSince >= Self.holdMs, candLooks >= 2 else { return Out(formNear: f.near, formRight: f.serverRight) }
        // Chưa thấy tan mà đội khác giao / đổi ô / đổi người → pha bóng ngắn đã xong
        if st == .served, let p = last, p.near == f.near, p.serverRight == f.serverRight, p.inBox == f.inBox { return Out(formNear: f.near, formRight: f.serverRight) }
        last = f; st = .served
        return Out(serve: f, formNear: f.near, formRight: f.serverRight)
    }

    private func formation(_ now: Int, _ tr: PlayerTracker) -> Serve? {
        let t = tr.tracks.compactMap { $0 }
        guard t.count == 4, t.filter({ now - $0.seenMs > Self.freshMs }).count <= 1,
              t.allSatisfy({ (tr.moved($0, now) ?? 99) <= Self.stillFt }) else { return nil }
        let nearF = serveOf(now, t[0], t[1], t[2], t[3], near: true)
        let farF = serveOf(now, t[2], t[3], t[0], t[1], near: false)
        // Cả 2 đội cùng khớp → đội đứng sâu hơn hẳn là đội giao
        if nearF != nil && farF != nil {
            func depth(_ i: Int, _ j: Int) -> Float { (abs(t[i].y - AutoCourt.net) + abs(t[j].y - AutoCourt.net)) / 2 }
            let dn = depth(0, 1), df = depth(2, 3)
            if df - dn >= 3 { return farF }
            if dn - df >= 3 { return nearF }
        }
        return nearF ?? farF
    }

    /// Đội (a, b) giao, đội (c, d) nhận?
    private func serveOf(_ now: Int, _ a: PlayerTracker.Track, _ b: PlayerTracker.Track, _ c: PlayerTracker.Track,
                         _ d: PlayerTracker.Track, near: Bool) -> Serve? {
        typealias T = PlayerTracker.Track
        let W = AutoCourt.width, L = AutoCourt.length, NET = AutoCourt.net
        guard now - c.seenMs <= Self.freshMs, now - d.seenMs <= Self.freshMs else { return nil }
        func fromBase(_ p: T) -> Float { near ? p.y : L - p.y }
        func fromNet(_ p: T) -> Float { abs(p.y - NET) }
        // Đứng hẳn ngoài biên dọc thì không giao được (sau vạch cuối sân toạ độ lệch nhiều hơn → lề rộng hơn)
        func off(_ p: T) -> Bool { let m: Float = fromBase(p) < 0 ? 3.5 : 2; return p.x < -m || p.x > W + m }
        if off(a) && off(b) { return nil }
        let out = off(a) ? a : off(b) ? b : nil
        let inCourt: [T] = [a, b].filter { $0 !== out }
        // Đội giao ở cuối sân, người sâu nhất đứng sau vạch
        if inCourt.contains(where: { fromBase($0) > Self.deepFt }) || inCourt.map(fromBase).min()! > Self.behindFt { return nil }
        // Đội nhận: k đứng trước, r = người nhận
        var (k, r) = fromNet(c) <= fromNet(d) ? (c, d) : (d, c)
        let recvOut = off(c) && !off(d) ? c : off(d) && !off(c) ? d : nil
        if let o = recvOut { k = o; r = o === c ? d : c }
        // Người nhận quyết định ô giao → phải đang thấy thật, trừ người nhận đội gần bị mép dưới hình cắt (đứng yên sau vạch)
        if now - r.seenMs > Self.recvFreshMs {
            guard !near, r.y <= -2.5, now - r.seenMs <= Self.freshMs, (-3...W + 3).contains(r.x), stoodStill(r, 1_500) else { return nil }
        }
        let aGone = now - a.seenMs > Self.recvFreshMs, bGone = now - b.seenMs > Self.recvFreshMs
        if aGone && bGone { return nil }
        let gone = aGone ? a : bGone ? b : nil
        if recvOut != nil {
            if fromNet(r) < 14 { return nil }
        } else {
            if fromNet(k) >= (near ? 19 : 16) || !(-7...W + 7).contains(k.x) { return nil }
            if fromNet(r) < fromNet(k) + 6 { return nil }
        }
        // Nhìn từ đội giao: đội gần phải = x lớn, đội xa phải = x nhỏ. Ô giao = chéo người nhận
        func rightness(_ p: T) -> Float { near ? p.x - W / 2 : W / 2 - p.x }
        let serverRight = rightness(r) < 0
        // 2 người đội nhận phải ở 2 nửa khác nhau (chỉ xét khi người trước đứng trong sân)
        if rightness(r) * rightness(k) > 0 && abs(rightness(k)) > 1 && (0.5...W - 0.5).contains(k.x) { return nil }
        func inHalf(_ p: T) -> Bool { (serverRight ? rightness(p) : -rightness(p)) > -2.5 }
        if let o = out, !inHalf(o === a ? b : a) { return nil }
        if let g = gone {
            // Người khuất phải ở ngoài biên, hoặc khuất lâu ở sát biên → người đang thấy là người giao
            let leftFrame = now - g.seenMs >= 4_000 && (g.x < 2 || g.x > W - 2)
            if ((-0.5...W + 0.5).contains(g.x) && !leftFrame) || !inHalf(g === a ? b : a) { return nil }
        }
        let cands = [a, b].filter { $0 !== gone && $0 !== out && inHalf($0) }
        guard !cands.isEmpty else { return nil }
        // Người giao: đứng sau hẳn (≥ 2 ft) người kia, không thì người gần vạch giữa hơn; lấn sang nửa kia > 1,5 ft thì chọn sau
        var deep = cands.filter { -(serverRight ? rightness($0) : -rightness($0)) <= 1.5 }
        if deep.isEmpty { deep = cands }
        let deepest = deep.max { fromNet($0) < fromNet($1) }!
        let server = deep.count == 2 && fromNet(deepest) - deep.map(fromNet).min()! >= 2 ? deepest
            : deep.min { abs($0.x - W / 2) < abs($1.x - W / 2) }!
        return Serve(atMs: now, near: near, server: server.id, partner: (server === a ? b : a).id, serverRight: serverRight, inBox: cands.map(\.id))
    }

    /// Đứng yên (lệch < 2 ft so với chỗ cuối) suốt [ms] trước lần cuối được thấy.
    private func stoodStill(_ t: PlayerTracker.Track, _ ms: Int) -> Bool {
        t.hist.contains { t.seenMs - $0.ms >= ms } &&
            t.hist.filter { t.seenMs - $0.ms <= ms }.allSatisfy { autoHypot($0.x - t.x, $0.y - t.y) < 2 }
    }
}

// MARK: - 1 camera: người → lượt giao

/// Mỗi lần nhìn của 1 camera: theo dõi 4 người → thế giao → chờ cú vung → lượt giao; bắt tay / rời sân → hết ván.
final class CourtScorer {
    /// [sig]: màu áo (3), + quần (3), + chiều cao ft (1). [arm]: độ cao tay so với vai. [ball]: điểm bóng trong tay.
    struct Det {
        let x: Float, y: Float, sig: [Float]?
        var arm: Float? = nil, ball: Float? = nil
    }
    struct Out {
        var serve: ServeSeen?
        var rallyStarted = false
        /// Dấu hiệu hết ván vừa thấy.
        var gameEnd: String?
        /// Đội nửa gần đang đứng thế giao? nil = không thấy thế giao.
        var formNear: Bool?
        /// Người giao đứng ô phải (nhìn từ đội giao)? Đi cùng formNear.
        var formRight: Bool?
        var logs: [String] = []
    }
    private typealias Spot = (x: Float, y: Float)

    let camKey: Int, nearSide: Int
    let tracker = PlayerTracker()
    private let judge = ServeJudge()
    var corner = false { didSet { tracker.corner = corner; judge.corner = corner } }

    private var netMeetSince = 0, netMeetLast = 0, leaveSince = 0, gameEndFired = false
    private var armHist = [[(ms: Int, arm: Float, clean: Bool)]](repeating: [], count: 4)
    private var ballHist = [[(ms: Int, p: Float)]](repeating: [], count: 4)
    /// Thế giao đã chốt, đang chờ cú vung + chỗ 4 người lần cuối còn thấy thế giao.
    private var held: ServeJudge.Serve?, heldAt = 0, heldPos: [Spot] = []
    /// Lượt chỉ có thế đứng: chờ xem đội giao có còn đổi chỗ không rồi mới báo.
    private var pend: (seen: ServeSeen, serve: ServeJudge.Serve, pos: [Spot], at: Int, moved: Bool)?
    /// Đã thấy 2 đội cùng lên gần lưới từ lượt giao báo gần nhất.
    private var played = false

    private static let NET = AutoCourt.net, W = AutoCourt.width, L = AutoCourt.length
    private static let swingWaitMs = 20_000, stanceConfirmMs = 2_500, movedWaitMs = 4_000
    private static let ballMin: Float = 0.3
    private static let swingArm: Float = -0.15, highArm: Float = 0.2, strongArm: Float = 0.3, lowArm: Float = -0.45

    init(camKey: Int, nearSide: Int) { self.camKey = camKey; self.nearSide = nearSide }

    /// Giữ 4 người đang theo dõi, chỉ bắt đầu lại phần nhận lượt giao.
    func reset() { judge.reset(); held = nil; played = false; pend = nil }

    func step(_ now: Int, _ raw: [Det]) -> Out {
        let NET = Self.NET, W = Self.W
        var out = Out()
        let dets = dropGhosts(raw), tr = tracker
        tr.update(now, dets.map { .init(x: $0.x, y: $0.y, sig: $0.sig) })
        let o = judge.update(now, tr)
        out.rallyStarted = o.rallyStarted; out.formNear = o.formNear; out.formRight = o.formRight
        readArms(now, dets, freshMs: 500)
        let t = tr.tracks
        func atNet(_ id: Int) -> Bool {
            t[id].map { now - $0.seenMs < 1_000 && abs($0.y - NET) <= 12 && (-2...W + 2).contains($0.x) } ?? false
        }
        if (atNet(0) || atNet(1)) && (atNet(2) || atNet(3)) { played = true }

        out.gameEnd = gameEnd(now, dets, served: o.serve != nil)

        func spots() -> [Spot] { t.map { ($0!.x, $0!.y) } }
        if held != nil && o.formNear != nil && t.allSatisfy({ $0 != nil }) { heldPos = spots() }

        // ---- Lượt chỉ-thế-đứng đang chờ xác nhận ----
        var confirmed: ServeSeen?
        if let p = pend {
            func confirm(suspect: Bool) { if suspect { p.seen.suspect = true }; confirmed = p.seen; pend = nil }
            let recvUp = pendRecvUp(now, p.serve, p.pos)
            let moved = !recvUp && !p.moved && pendCrossed(now, p.serve, p.pos)
            let recvBack = !recvUp && !moved && o.serve.map { $0.near != p.serve.near } ?? false && pendRecvBack(now, p.serve, p.pos)
            let again = judge.latest.map { $0.atMs >= p.at && $0.near == p.serve.near && $0.server != p.serve.server } ?? false
            if p.moved && again && serverStayed(p.serve, p.pos) {
                out.logs.append("(bỏ lượt chỉ-thế-đứng lúc nãy: đội đó đổi chỗ xong vào lại thế giao)")
                pend = nil
            } else if recvUp {
                confirm(suspect: p.moved)
            } else if recvBack {
                out.logs.append("lượt chỉ-thế-đứng lúc nãy: người nhận gần lưới lùi về cuối sân → báo kèm nghi ngờ")
                confirm(suspect: true)
            } else if moved {
                out.logs.append("lượt chỉ-thế-đứng lúc nãy: 1 người đội giao đi sang nửa kia ở cuối sân → nghi ngờ, chờ thêm")
                pend!.moved = true; pend!.at = now
            } else if o.serve != nil || now - p.at >= (p.moved ? Self.movedWaitMs : Self.stanceConfirmMs) {
                confirm(suspect: p.moved)
            }
        }

        // ---- Lượt giao: giữ tới lúc thấy cú vung hoặc thế giao tan ----
        if let sv = o.serve, held == nil || held!.near != sv.near || held!.serverRight != sv.serverRight {
            if held != nil { out.logs.append("thế giao đổi sang thế khác trước khi đánh → bỏ") }
            held = sv; heldAt = now; heldPos = spots()
            out.logs.append("chờ cú vung giao bóng…")
        }
        var hit: ServeJudge.Serve?, swing: Int?, stanceOnly = false
        if let h = held {
            if let sw = swingOf(h) {
                hit = h; swing = sw; held = nil
            } else if o.rallyStarted && repositioned(now, h) {
                out.logs.append("thế giao tan vì người đội giao đổi chỗ sang ô kia (chưa giao) → bỏ"); held = nil
            } else if o.rallyStarted || now - heldAt >= Self.swingWaitMs {
                // Không thấy cú vung → người cầm bóng, không thì theo thế đứng (lần cuối, nếu người đó đứng sau hẳn)
                if let b = ballOf(h) {
                    out.logs.append("không thấy cú vung → người cầm bóng trước khi giao")
                    hit = h; swing = b
                } else {
                    func depth(_ id: Int) -> Float { t[id].map { abs($0.y - NET) } ?? 0 }
                    let l = judge.latest.flatMap { l in
                        l.near == h.near && l.serverRight == h.serverRight && l.atMs >= heldAt &&
                            (l.server == h.server || depth(l.server) - depth(h.server) >= 2) ? l : nil
                    }
                    out.logs.append("không thấy cú vung → theo thế đứng")
                    hit = l ?? h; stanceOnly = true
                }
                held = nil
            }
        }
        if let h = hit {
            let seen = makeSeen(h, swing)
            if stanceOnly && confirmed == nil {
                pend = (seen, h, heldPos, now, false)
                out.logs.append("(chờ 2,5 s xem đội giao có còn đổi chỗ không)")
            } else { out.serve = seen }
        }
        if out.serve == nil { out.serve = confirmed }
        return out
    }

    /// 2 người gặp nhau ở lưới ≥ 1,5 s, hoặc ≥ 3 người ra ngoài biên ≥ 2 s.
    private func gameEnd(_ now: Int, _ dets: [Det], served: Bool) -> String? {
        let NET = Self.NET, W = Self.W, t = tracker.tracks
        var why: String?
        if served { gameEndFired = false }
        let close = dets.filter { abs($0.y - NET) <= 4 && (-3...W + 3).contains($0.x) }
        let meet = close.indices.contains { i in close.indices.dropFirst(i + 1).contains { autoHypot(close[i].x - close[$0].x, close[i].y - close[$0].y) <= 3 } }
        func nearNet(_ i: Int) -> PlayerTracker.Track? { t[i].flatMap { now - $0.seenMs < 2_500 && abs($0.y - NET) <= 4 ? $0 : nil } }
        let trackMeet = (0...1).contains { i in (2...3).contains { j in
            guard let a = nearNet(i), let b = nearNet(j) else { return false }
            return autoHypot(a.x - b.x, a.y - b.y) <= 3
        } }
        if meet || trackMeet { netMeetLast = now }
        if now - netMeetLast > 1_500 { netMeetSince = 0 } else {
            if netMeetSince == 0 { netMeetSince = now }
            if now - netMeetSince >= 1_500 && !gameEndFired { gameEndFired = true; why = "2 người gặp nhau ở lưới ≥ 1,5 s" }
        }
        let offCount = t.filter { $0.map { now - $0.seenMs < 30_000 && ($0.x < -1.5 || $0.x > W + 1.5) } ?? false }.count
        if offCount < 3 || served { leaveSince = 0 } else {
            if leaveSince == 0 { leaveSince = now }
            if now - leaveSince >= 2_000 && !gameEndFired { gameEndFired = true; why = "\(offCount) người ra ngoài biên ≥ 2 s" }
        }
        return why
    }

    /// Bỏ "bóng ma": khung chỉ ôm đầu–vai 1 người bị che ở nửa xa → thành 1 người đứng ngay sau người thật 3–11 ft.
    private func dropGhosts(_ d: [Det]) -> [Det] {
        let far = d.indices.filter { d[$0].y >= Self.NET && (-3...Self.W + 3).contains(d[$0].x) }
        if far.count <= 2 { return d }
        let ghosts = far.filter { g in far.contains { p in p != g && abs(d[p].x - d[g].x) <= 1.5 && (3...11).contains(d[g].y - d[p].y) } }
        return ghosts.isEmpty || far.count - ghosts.count < 2 ? d : d.indices.filter { !ghosts.contains($0) }.map { d[$0] }
    }

    private func team(_ near: Bool) -> [Int] { near ? [0, 1] : [2, 3] }
    private func toNet(_ y: Float) -> Float { abs(y - Self.NET) }
    private func fromBase(_ near: Bool, _ y: Float) -> Float { near ? y : Self.L - y }

    /// Người nhận đứng sâu đã tiến lên ≥ 3 ft vào trong sân → chắc chắn đã giao.
    private func pendRecvUp(_ now: Int, _ h: ServeJudge.Serve, _ pos: [Spot]) -> Bool {
        team(!h.near).contains { id in
            guard let t = tracker.tracks[id], pos.indices.contains(id) else { return false }
            let d0 = toNet(pos[id].y)
            return now - t.seenMs < 800 && d0 >= 12 && d0 - toNet(t.y) >= 3 && fromBase(!h.near, t.y) >= 2
        }
    }

    /// Người nhận đứng gần lưới hơn lại lùi về sát vạch cuối = đội đó đang về chỗ để giao.
    private func pendRecvBack(_ now: Int, _ h: ServeJudge.Serve, _ pos: [Spot]) -> Bool {
        guard let k = team(!h.near).filter({ pos.indices.contains($0) }).min(by: { toNet(pos[$0].y) < toNet(pos[$1].y) }),
              let t = tracker.tracks[k] else { return false }
        return now - t.seenMs < 800 && toNet(t.y) - toNet(pos[k].y) >= 3 && fromBase(!h.near, t.y) < 4
    }

    private func serverStayed(_ h: ServeJudge.Serve, _ pos: [Spot]) -> Bool {
        guard let t = tracker.tracks[h.server], pos.indices.contains(h.server) else { return false }
        return (t.x - Self.W / 2) * (pos[h.server].x - Self.W / 2) > 0
    }

    /// 1 người đội giao đi hẳn sang nửa kia mà vẫn ở cuối sân = đang đổi chỗ.
    private func pendCrossed(_ now: Int, _ h: ServeJudge.Serve, _ pos: [Spot]) -> Bool {
        let mid = Self.W / 2
        return team(h.near).contains { id in
            guard let t = tracker.tracks[id], pos.indices.contains(id) else { return false }
            let x0 = pos[id].x
            return now - t.seenMs < 800 && fromBase(h.near, t.y) < 4 && abs(x0 - mid) >= 2 && (t.x - mid) * (x0 - mid) < 0 && abs(t.x - x0) >= 3
        }
    }

    /// Thế giao tan vì 1 người đội giao đi ngang về phía nửa kia, không phải vì giao (giao thật thì đội nhận tiến lên).
    private func repositioned(_ now: Int, _ h: ServeJudge.Serve) -> Bool {
        let mid = Self.W / 2
        if team(!h.near).contains(where: { id in
            guard let t = tracker.tracks[id], heldPos.indices.contains(id) else { return false }
            return toNet(heldPos[id].y) - toNet(t.y) >= 3
        }) { return false }
        return team(h.near).contains { id in
            guard let t = tracker.tracks[id], heldPos.indices.contains(id) else { return false }
            let x0 = heldPos[id].x
            return now - t.seenMs < 800 && fromBase(h.near, t.y) < 6 && abs(t.x - x0) >= 4 && abs(t.x - mid) < abs(x0 - mid)
        }
    }

    /// Lần đọc tay riêng, không kèm tìm người (dòng P trong file .rec của Tab; iPhone gửi tay kèm luôn mỗi lần quét).
    func arms(_ now: Int, _ dets: [Det]) { readArms(now, dets, freshMs: 1_500) }

    /// Gán độ cao tay / bóng đọc được cho người gần nhất (≤ 3 ft).
    private func readArms(_ now: Int, _ dets: [Det], freshMs: Int) {
        let ts = tracker.tracks.compactMap { $0 }
        for (i, d) in dets.enumerated() {
            guard let arm = d.arm, let t = ts.filter({ now - $0.seenMs < freshMs })
                .min(by: { autoHypot($0.x - d.x, $0.y - d.y) < autoHypot($1.x - d.x, $1.y - d.y) }),
                autoHypot(t.x - d.x, t.y - d.y) <= 3 else { continue }
            // "Sạch" = đồng đội cũng thấy rõ ở lần này hoặc đứng xa (không lẫn tay người bên cạnh)
            let clean = tracker.tracks[t.id ^ 1].map { m in
                autoHypot(m.x - t.x, m.y - t.y) >= 8 || dets.enumerated().contains { $0.offset != i && autoHypot($0.element.x - m.x, $0.element.y - m.y) <= 3 }
            } ?? true
            armHist[t.id].append((now, arm, clean))
            armHist[t.id].removeAll { now - $0.ms > 5_000 }
            if clean, let b = d.ball {
                ballHist[t.id].append((now, b))
                ballHist[t.id].removeAll { now - $0.ms > 15_000 }
            }
        }
    }

    /// Người cầm bóng lúc chờ giao: thấy bóng ở nhiều lần đọc, đồng đội thì không lần nào.
    private func ballOf(_ h: ServeJudge.Serve) -> Int? {
        let ids = team(h.near)
        let reads = ids.map { ballHist[$0].filter { $0.ms >= heldAt - 3_000 }.map(\.p) }
        if reads.contains(where: \.isEmpty) { return nil }
        let hits = reads.map { $0.filter { $0 >= Self.ballMin }.count }
        guard hits[0] != hits[1] else { return nil }
        let k = hits[0] > hits[1] ? 0 : 1
        return hits[k] >= (h.near ? 2 : 3) && hits[1 - k] == 0 ? ids[k] : nil
    }

    /// Người đội giao trong nửa ô giao vừa vung tay (từ lúc chốt thế giao − 1 s).
    private func swingOf(_ h: ServeJudge.Serve) -> Int? {
        team(h.near).filter { id in
            guard h.inBox.contains(id), let last = armHist[id].last, last.ms >= heldAt - 1_000, last.arm > Self.swingArm, last.clean,
                  last.arm > Self.highArm || armHist[id].contains(where: { $0.ms < last.ms && last.ms - $0.ms <= 4_000 && $0.arm < Self.lowArm })
            else { return false }
            // Khác người thế đứng đoán → cú vung phải rõ (camera góc: hoặc là người mà thế đứng gần nhất đoán)
            return id == h.server || last.arm >= Self.strongArm ||
                (corner && judge.latest.map { $0.near == h.near && $0.serverRight == h.serverRight && $0.atMs >= heldAt && $0.server == id } ?? false)
        }.max { armHist[$0].last!.arm < armHist[$1].last!.arm }
    }

    private func makeSeen(_ sv: ServeJudge.Serve, _ swing: Int?) -> ServeSeen {
        let tr = tracker
        var server = sv.server, partner = sv.partner, inBox = sv.inBox
        if let s = swing, tr.tracks[s] != nil {
            server = s; partner = s ^ 1
            if !inBox.contains(s) { inBox.append(s) }
        }
        let seen = ServeSeen(side: sv.near ? nearSide : 1 - nearSide, serverRight: sv.serverRight)
        seen.serverTrack = camKey + tr.key(server)
        seen.partnerTrack = camKey + tr.key(partner)
        seen.inBox = inBox.map { camKey + tr.key($0) }
        for id in inBox + [server, partner] { if let t = tr.tracks[id], let s = t.recentSig ?? t.sig { seen.looks[camKey + tr.key(id)] = s } }
        seen.swing = swing != nil
        seen.playedBefore = played
        played = false
        return seen
    }
}

// MARK: - Ghép 2 camera

/// Chọn lượt giao từ nhiều camera. 2 camera ở 2 phía sân: lượt giao của đội nào lấy từ camera gần đội đó, bản của camera xa giữ
/// 4 s phòng camera gần không thấy. Còn lại: chỉ tính theo 1 camera "dẫn".
final class CamFusion {
    struct Out { var serves: [ServeSeen] = [], rallyStarted = false, gameEnd = false }

    private struct Cam { let nearSide: Int; var fullMs: Int, cover: Float = 0.5, looks = 0 }
    private var cams: [String: Cam] = [:]
    private(set) var lead: String?
    private var leadSeen = 0
    private var nearServe: [Int: Int] = [:]
    private var pend: (seen: ServeSeen, until: Int)?
    private var lastRally = Int.min / 2, lastGameEnd = Int.min / 2

    static let farWaitMs = 4_000
    private static let aliveMs = 10_000, leadSwitchMs = 10_000, coverMinLooks = 60

    func reset() { cams = [:]; lead = nil; nearServe = [:]; pend = nil }

    /// Có camera đang theo dõi được ở cả 2 phía sân?
    func dual(_ now: Int) -> Bool {
        let s = cams.values.filter { now - $0.fullMs <= Self.aliveMs && !weak($0) }
        return s.contains { $0.nearSide == 0 } && s.contains { $0.nearSide == 1 }
    }

    /// Thấy đủ 4 người ít hơn hẳn camera kia.
    private func weak(_ c: Cam) -> Bool {
        guard c.looks >= Self.coverMinLooks, let best = cams.values.filter({ $0.looks >= Self.coverMinLooks }).map(\.cover).max() else { return false }
        return c.cover < best * 0.65
    }

    /// [full] = đủ 4 người mới thấy. [pinned] = camera cuối sân được ghim để tính điểm.
    func step(_ now: Int, _ id: String, nearSide: Int, full: Bool, pinned: String?, serve: ServeSeen?, rallyStarted: Bool, gameEnd: Bool) -> Out {
        var info = cams[id] ?? Cam(nearSide: nearSide, fullMs: Int.min / 2)
        if full { info.fullMs = now }
        info.looks += 1; info.cover += ((full ? 1 : 0) - info.cover) * 0.005
        cams[id] = info
        var out = Out()
        if pinned != nil || !dual(now) {
            if let p = pend { out.serves.append(p.seen); pend = nil }
            if pinned != nil { lead = pinned }
            else if full && !weak(info) && (lead == nil || lead == id || now - leadSeen > Self.leadSwitchMs) { lead = id; leadSeen = now }
            if lead == id { out.rallyStarted = rallyStarted; if let s = serve { out.serves.append(s) } }
            out.gameEnd = gameEnd
            return out
        }
        if let p = pend, now >= p.until { out.serves.append(p.seen); pend = nil }
        if let s = serve {
            if s.side == nearSide {
                if pend?.seen.side == s.side { pend = nil }
                nearServe[s.side] = now
                out.serves.append(s)
            } else if let at = nearServe[s.side], now - at <= Self.farWaitMs {
                // camera gần vừa báo lượt này
            } else if !cams.values.contains(where: { $0.nearSide == s.side && now - $0.fullMs <= Self.aliveMs }) {
                out.serves.append(s)
            } else {
                if let p = pend { out.serves.append(p.seen) }
                pend = (s, now + Self.farWaitMs)
            }
        }
        if rallyStarted && now - lastRally > 2_000 { lastRally = now; out.rallyStarted = true }
        if gameEnd && now - lastGameEnd > 10_000 { lastGameEnd = now; out.gameEnd = true }
        return out
    }
}
