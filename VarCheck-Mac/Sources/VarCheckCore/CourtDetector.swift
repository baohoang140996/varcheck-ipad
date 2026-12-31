import Foundation

/// Tự kẻ vạch sân từ 1 ảnh camera — chép từ auto/CourtDetector.kt của bản Android.
///
/// 1. Tìm điểm "vạch sơn": sáng hơn hẳn 2 bên (nét mảnh), theo 4 hướng.
/// 2. Tìm đường thẳng (Hough).
/// 3. Thử ghép 2 đường làm 2 biên dọc + 2 đường làm 2 vạch ngang → khuôn sân chuẩn 20×44 ft chiếu lên ảnh;
///    chấm điểm theo số điểm khuôn rơi đúng vạch sơn → chọn cách khớp nhất.
/// 4. Tinh chỉnh từng góc từng chút cho khớp nhất.
public enum CourtDetector {
    /// [corners] = 8 số (x,y chuẩn hoá 0…1) của góc sân (0,0),(20,0),(0,44),(20,44). [fit] = tỉ lệ khuôn sân nằm đúng vạch.
    public struct Result {
        public let corners: [Float]
        public let fit: Float
    }

    static let workW = 640
    static let lineT: Float = 14
    static let miss: Float = 1.2
    static let maxLines = 36
    static let topFine = 300
    static let nRefine = 8
    static let tpl: [Float] = [0, 0, 20, 0, 0, 44, 20, 44]

    static let segs: [[Float]] = [
        [0, 0, 0, 44], [20, 0, 20, 44],     // biên dọc
        [0, 0, 20, 0], [0, 44, 20, 44],     // cuối sân
        [0, 15, 20, 15], [0, 29, 20, 29],   // vạch bếp
        [10, 0, 10, 15], [10, 29, 10, 44],  // vạch giữa
    ]
    static let samples: [Float] = {
        var l = [Float]()
        for s in segs {
            let len = hypot(s[2] - s[0], s[3] - s[1]), n = Int(len / 0.5)
            for i in 0...n {
                let t = Float(i) / Float(n)
                l.append(s[0] + (s[2] - s[0]) * t)
                l.append(s[1] + (s[3] - s[1]) * t)
            }
        }
        return l
    }()

    /// [lum]: độ sáng 0…255 từng điểm ảnh, cỡ w×h (nên thu nhỏ về bề ngang ≤ 640 trước).
    public static func detect(w: Int, h: Int, lum: [Float]) -> Result? {
        guard w > 20, h > 20, lum.count == w * h else { return nil }
        // ---- 2. điểm vạch sơn ----
        var mask = [Bool](repeating: false, count: w * h)
        let k = 3
        let dirs = [(1, 0), (0, 1), (1, 1), (1, -1)]
        for y in k..<(h - k) {
            for x in k..<(w - k) {
                let v = lum[y * w + x]
                guard v >= 90 else { continue }
                var best: Float = 0
                for d in dirs {
                    let a = lum[(y - d.1 * k) * w + (x - d.0 * k)], b = lum[(y + d.1 * k) * w + (x + d.0 * k)]
                    let r = min(v - a, v - b)
                    if r > best { best = r }
                }
                if best >= lineT { mask[y * w + x] = true }
            }
        }
        let dil = dilate(mask, w, h)
        // ---- 3. Hough ----
        let nT = 180, diag = Int(hypot(Float(w), Float(h))) + 1, nR = 2 * diag + 1
        var acc = [Int32](repeating: 0, count: nT * nR)
        let cs = (0..<nT).map { Float(cos(Double($0) * .pi / Double(nT))) }
        let sn = (0..<nT).map { Float(sin(Double($0) * .pi / Double(nT))) }
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                for t in 0..<nT {
                    let r = Int((Float(x) * cs[t] + Float(y) * sn[t]).rounded()) + diag
                    acc[t * nR + r] += 1
                }
            }
        }
        var lines = [(th: Float, r: Float)]()
        let minVotes = Int32(max(25, w / 20))
        let order = acc.indices.filter { acc[$0] >= minVotes }.sorted { acc[$0] > acc[$1] }
        for i in order {
            let t = i / nR, r = Float(i % nR - diag)
            let th = Float(Double(t) * .pi / Double(nT))
            if lines.contains(where: { sameLine($0.th, $0.r, th, r) }) { continue }
            lines.append((th, r))
            if lines.count >= maxLines { break }
        }
        guard lines.count >= 4 else { return nil }
        // ---- 4. thử ghép ----
        var pairs = [(Int, Int)]()
        for a in lines.indices { for b in (a + 1)..<lines.count { pairs.append((a, b)) } }
        let ys: [[Float]] = [[0, 44], [0, 29], [29, 0], [15, 29]]
        var cands = [(H: [Float], s: Float)]()
        let W = Float(w), Hh = Float(h)
        for p in pairs {
            for q in pairs {
                if q.0 == p.0 || q.0 == p.1 || q.1 == p.0 || q.1 == p.1 { continue }
                guard let c00 = inter(lines[p.0], lines[q.0]), let c10 = inter(lines[p.1], lines[q.0]),
                      let c01 = inter(lines[p.0], lines[q.1]), let c11 = inter(lines[p.1], lines[q.1]) else { continue }
                if [c00, c10, c01, c11].contains(where: { $0.0 < -W || $0.0 > 2 * W || $0.1 < -Hh || $0.1 > 2 * Hh }) { continue }
                if !convex(c00, c10, c11, c01) { continue }
                let img: [Float] = [c00.0, c00.1, c10.0, c10.1, c01.0, c01.1, c11.0, c11.1]
                for yv in ys {
                    guard let H = homography([0, yv[0], 20, yv[0], 0, yv[1], 20, yv[1]], img) else { continue }
                    let s = score(H, 6, dil, nil, w, h)
                    if s > 0 { cands.append((H, s)) }
                }
            }
        }
        guard !cands.isEmpty else { return nil }
        cands.sort { $0.s > $1.s }
        let fine = cands.prefix(topFine).map { ($0.H, score($0.H, 1.5, dil, mask, w, h) + sizeBonus($0.H, w, h)) }.sorted { $0.1 > $1.1 }
        var seeds = [[Float]]()
        for (H, _) in fine {
            let c = cornersOf(H)
            if seeds.contains(where: { o in (0..<8).map { abs(o[$0] - c[$0]) }.max()! < 15 }) { continue }
            seeds.append(c)
            if seeds.count >= nRefine { break }
        }
        guard var cor = seeds.first else { return nil }
        var cur: Float = -1e9
        for seed in seeds {
            let (c, sc) = refine(seed, dil, mask, w, h)
            guard let hc = homography(tpl, c) else { continue }
            let tot = sc + sizeBonus(hc, w, h)
            if tot > cur { cur = tot; cor = c }
        }
        guard let Hf = homography(tpl, cor) else { return nil }
        let fit = fitRatio(Hf, dil, w, h)
        return Result(corners: (0..<8).map { $0 % 2 == 0 ? cor[$0] / W : cor[$0] / Hh }, fit: fit)
    }

    /// Ảnh RGBA/BGRA 8 bit → độ sáng, thu nhỏ về bề ngang ≤ 640.
    public static func luminance(width sw: Int, height sh: Int, bytesPerRow: Int, bgra: Bool, data: UnsafePointer<UInt8>) -> (w: Int, h: Int, lum: [Float]) {
        let w = min(workW, sw), h = Int((Float(sh) * Float(w) / Float(sw)).rounded())
        var lum = [Float](repeating: 0, count: w * h)
        let sx = Float(sw) / Float(w), sy = Float(sh) / Float(h)
        let (ri, bi) = bgra ? (2, 0) : (0, 2)
        for y in 0..<h {
            let y0 = Int(Float(y) * sy), y1 = min(sh, max(y0 + 1, Int(Float(y + 1) * sy)))
            for x in 0..<w {
                let x0 = Int(Float(x) * sx), x1 = min(sw, max(x0 + 1, Int(Float(x + 1) * sx)))
                var s: Float = 0, n = 0
                for yy in y0..<y1 {
                    let row = data + yy * bytesPerRow
                    for xx in x0..<x1 {
                        let p = row + xx * 4
                        s += 0.299 * Float(p[ri]) + 0.587 * Float(p[1]) + 0.114 * Float(p[bi])
                        n += 1
                    }
                }
                lum[y * w + x] = n > 0 ? s / Float(n) : 0
            }
        }
        return (w, h, lum)
    }

    static func refine(_ start: [Float], _ dil: [Bool], _ mask: [Bool], _ w: Int, _ h: Int) -> ([Float], Float) {
        var cor = start
        guard let h0 = homography(tpl, cor) else { return (start, -1e9) }
        var cur = score(h0, 1.5, dil, mask, w, h)
        for step: Float in [8, 4, 2, 1, 0.5] {
            var improved = true, rounds = 0
            while improved, rounds < 30 {
                rounds += 1
                improved = false
                for i in 0..<8 {
                    for sgn: Float in [1, -1] {
                        var t = cor
                        t[i] += sgn * step
                        guard let H = homography(tpl, t) else { continue }
                        let s = score(H, 1.5, dil, mask, w, h)
                        if s > cur + 1e-3 { cur = s; cor = t; improved = true }
                    }
                }
            }
        }
        return (cor, cur)
    }

    static func cornersOf(_ H: [Float]) -> [Float] {
        var o = [Float](repeating: 0, count: 8)
        for i in 0..<4 {
            let p = proj(H, tpl[i * 2], tpl[i * 2 + 1])
            o[i * 2] = p.0
            o[i * 2 + 1] = p.1
        }
        return o
    }

    static func score(_ H: [Float], _ step: Float, _ dil: [Bool], _ mask: [Bool]?, _ w: Int, _ h: Int) -> Float {
        var s: Float = 0, inside = 0, total = 0
        for g in segs {
            let d0 = H[6] * g[0] + H[7] * g[1] + 1, d1 = H[6] * g[2] + H[7] * g[3] + 1
            if d0 <= 1e-6 || d1 <= 1e-6 { return -1e9 }
            let x0 = (H[0] * g[0] + H[1] * g[1] + H[2]) / d0, y0 = (H[3] * g[0] + H[4] * g[1] + H[5]) / d0
            let x1 = (H[0] * g[2] + H[1] * g[3] + H[2]) / d1, y1 = (H[3] * g[2] + H[4] * g[3] + H[5]) / d1
            let len = hypot(x1 - x0, y1 - y0) / step
            guard len.isFinite else { return -1e9 }
            let n = Int(len)
            if n > 4 * (w + h) { return -1e9 }
            for i in 0...n {
                let t: Float = n == 0 ? 0 : Float(i) / Float(n)
                let x = Int((x0 + (x1 - x0) * t).rounded()), y = Int((y0 + (y1 - y0) * t).rounded())
                total += 1
                if x < 0 || y < 0 || x >= w || y >= h { continue }
                inside += 1
                let j = y * w + x
                s += mask?[j] == true ? 1 : dil[j] ? 0.6 : -miss
            }
        }
        if Float(inside) < Float(total) * 0.55 { return -1e9 }
        return s * step
    }

    static func fitRatio(_ H: [Float], _ dil: [Bool], _ w: Int, _ h: Int) -> Float {
        var hit = 0, inside = 0, i = 0
        while i < samples.count {
            let p = proj(H, samples[i], samples[i + 1])
            i += 2
            guard p.0.isFinite, p.1.isFinite else { continue }
            let x = Int(p.0.rounded()), y = Int(p.1.rounded())
            if x < 0 || y < 0 || x >= w || y >= h { continue }
            inside += 1
            if dil[y * w + x] { hit += 1 }
        }
        return inside == 0 ? 0 : Float(hit) / Float(inside)
    }

    /// Sân to + gần giữa hình được cộng chút (sân bên cạnh thường nhỏ và lệch).
    static func sizeBonus(_ H: [Float], _ w: Int, _ h: Int) -> Float {
        let c = cornersOf(H)
        let a1: Float = (c[2] - c[0]) * (c[5] - c[1]) - (c[4] - c[0]) * (c[3] - c[1])
        let a2: Float = (c[6] - c[2]) * (c[5] - c[3]) - (c[4] - c[2]) * (c[7] - c[3])
        let area = abs(a1) / 2 + abs(a2) / 2
        let m = proj(H, 10, 22)
        let off = hypot(m.0 / Float(w) - 0.5, m.1 / Float(h) - 0.5)
        return 40 * min(1, area / Float(w * h)) - 60 * off
    }

    static func proj(_ H: [Float], _ x: Float, _ y: Float) -> (Float, Float) {
        let d = H[6] * x + H[7] * y + 1
        return ((H[0] * x + H[1] * y + H[2]) / d, (H[3] * x + H[4] * y + H[5]) / d)
    }

    /// Ma trận chiếu (8 hệ số, h33 = 1) đưa 4 điểm [src] → [dst].
    public static func homography(_ src: [Float], _ dst: [Float]) -> [Float]? {
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let x = Double(src[i * 2]), y = Double(src[i * 2 + 1]), u = Double(dst[i * 2]), v = Double(dst[i * 2 + 1])
            a[i * 2] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[i * 2 + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        for c in 0..<8 {
            var p = c
            for r in (c + 1)..<8 where abs(a[r][c]) > abs(a[p][c]) { p = r }
            if abs(a[p][c]) < 1e-9 { return nil }
            a.swapAt(c, p)
            for r in 0..<8 where r != c {
                let f = a[r][c] / a[c][c]
                if f != 0 { for k in c...8 { a[r][k] -= f * a[c][k] } }
            }
        }
        return (0..<8).map { Float(a[$0][8] / a[$0][$0]) }
    }

    static func inter(_ l1: (th: Float, r: Float), _ l2: (th: Float, r: Float)) -> (Float, Float)? {
        let a1 = cos(l1.th), b1 = sin(l1.th), a2 = cos(l2.th), b2 = sin(l2.th)
        let det = a1 * b2 - a2 * b1
        if abs(det) < 1e-4 { return nil }
        return ((l1.r * b2 - l2.r * b1) / det, (a1 * l2.r - a2 * l1.r) / det)
    }

    static func convex(_ a: (Float, Float), _ b: (Float, Float), _ c: (Float, Float), _ d: (Float, Float)) -> Bool {
        let q = [a, b, c, d]
        let s = (0..<4).map { i -> Bool in
            let p = q[i], n = q[(i + 1) % 4], m = q[(i + 2) % 4]
            let u: Float = (n.0 - p.0) * (m.1 - n.1)
            let v: Float = (n.1 - p.1) * (m.0 - n.0)
            return u - v > 0
        }
        return Set(s).count == 1
    }

    static func sameLine(_ t1: Float, _ r1: Float, _ t2: Float, _ r2: Float) -> Bool {
        let dt = abs(t1 - t2), tol = 3 * Float.pi / 180
        if dt < tol { return abs(r1 - r2) < 10 }
        if Float.pi - dt < tol { return abs(r1 + r2) < 10 }
        return false
    }

    static func dilate(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var o = [Bool](repeating: false, count: m.count)
        for y in 0..<h {
            for x in 0..<w where m[y * w + x] {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let xx = x + dx, yy = y + dy
                        if xx >= 0, xx < w, yy >= 0, yy < h { o[yy * w + xx] = true }
                    }
                }
            }
        }
        return o
    }
}
