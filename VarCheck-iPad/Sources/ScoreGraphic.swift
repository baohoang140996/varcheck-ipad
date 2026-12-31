import UIKit
import VarCheckCore

/// Bảng điểm trên hình live, cùng kiểu với bản Android (vẽ cho khung rộng 2300, thu về khung thật).
enum ScoreGraphic {
    static let refWidth: CGFloat = 2300
    private static let navy = UIColor(red: 7 / 255, green: 11 / 255, blue: 22 / 255, alpha: 1)
    private static let blue = UIColor(red: 18 / 255, green: 76 / 255, blue: 178 / 255, alpha: 1)
    private static let muted = UIColor(red: 150 / 255, green: 165 / 255, blue: 190 / 255, alpha: 1)

    struct Style {
        var title = ""
        var titleScale: CGFloat = 1
        var logo: CGImage?
        var clock: String?
        /// > 1: vẽ nét hơn cho bảng phóng to / live 4K.
        var px: CGFloat = 1.5
    }

    static func render(_ s: ScoreState, _ st: Style) -> (image: CGImage, size: CGSize)? {
        let title = st.title.trimmingCharacters(in: .whitespaces)
        let ts = min(1.6, max(0.6, st.titleScale))
        let rowH: CGFloat = 64, pad: CGFloat = 18, scoreW: CGFloat = 84, ballsW: CGFloat = 70, stripe: CGFloat = 6
        let titleH: CGFloat = title.isEmpty && st.clock == nil ? 0 : 44 * ts
        let players = s.names.contains { $0.contains("/") }
        let nameW: CGFloat = players ? 500 : 320
        let gamesW: CGFloat = s.games.contains { $0 > 0 } ? 48 : 0
        let logoW = st.logo == nil ? 0 : rowH * 2 + stripe
        let board = logoW + (st.logo == nil ? 0 : 4) // vạch xanh ngăn logo và tên
        let w = board + pad + nameW + ballsW + gamesW + scoreW
        let h = titleH + rowH * 2 + stripe
        let px = st.px
        guard let c = CGContext(data: nil, width: Int(w * px), height: Int(h * px), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Gốc trên trái như bản Android
        c.translateBy(x: 0, y: h * px)
        c.scaleBy(x: px, y: -px)
        UIGraphicsPushContext(c)
        defer { UIGraphicsPopContext() }

        func fill(_ col: UIColor, _ x: CGFloat, _ y: CGFloat, _ ww: CGFloat, _ hh: CGFloat) {
            c.setFillColor(col.cgColor)
            c.fill(CGRect(x: x, y: y, width: ww, height: hh))
        }
        func attrs(_ size: CGFloat, _ col: UIColor) -> [NSAttributedString.Key: Any] {
            [.font: UIFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: col]
        }
        func text(_ t: String, _ a: [NSAttributedString.Key: Any], x: CGFloat, midY: CGFloat, max: CGFloat, center: Bool = false) -> CGFloat {
            var t = t
            var sz = (t as NSString).size(withAttributes: a)
            while sz.width > max, t.count > 2 {
                t = String(t.replacingOccurrences(of: "…", with: "").dropLast()) + "…"
                sz = (t as NSString).size(withAttributes: a)
            }
            (t as NSString).draw(at: CGPoint(x: center ? x - sz.width / 2 : x, y: midY - sz.height / 2), withAttributes: a)
            return sz.width
        }

        c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: 16, cornerHeight: 16, transform: nil))
        c.clip()
        fill(navy, 0, 0, w, h)
        if titleH > 0 {
            fill(blue, 0, 0, w, titleH)
            var clockW: CGFloat = 0
            if let t = st.clock {
                let f = UIFont.monospacedDigitSystemFont(ofSize: 26 * ts, weight: .bold)
                let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white]
                clockW = ("88:88:88" as NSString).size(withAttributes: a).width + 2 * pad
                fill(UIColor(white: 0, alpha: 0.43), w - clockW, 0, clockW, titleH)
                _ = text(t, a, x: w - clockW / 2, midY: titleH / 2, max: clockW, center: true)
            }
            if !title.isEmpty { _ = text(title.uppercased(), attrs(26 * ts, .white), x: pad, midY: titleH / 2, max: w - clockW - 2 * pad) }
        }
        let scoreX = w - scoreW
        fill(blue, scoreX, titleH, scoreW, rowH * 2)
        fill(blue, board, h - stripe, w - board, stripe)
        if let l = st.logo {
            let cell = h - titleH
            let k = (min(logoW, cell) - 16) / CGFloat(max(l.width, l.height))
            let (lw, lh) = (CGFloat(l.width) * k, CGFloat(l.height) * k)
            c.saveGState()
            c.interpolationQuality = .high
            c.translateBy(x: (logoW - lw) / 2, y: titleH + (cell + lh) / 2)
            c.scaleBy(x: 1, y: -1)
            c.draw(l, in: CGRect(x: 0, y: 0, width: lw, height: lh))
            c.restoreGState()
            fill(blue, logoW, titleH, board - logoW, cell)
        }
        for t in 0...1 {
            let top = titleH + CGFloat(t) * rowH
            let mid = top + rowH / 2
            if t == 1 { fill(UIColor(white: 1, alpha: 0.25), board + pad, top - 1, w - board - pad, 2) }
            let serving = s.serving == t && s.gameWinner == nil
            let col = serving || s.gameWinner == t ? UIColor.white : UIColor(red: 0.84, green: 0.87, blue: 0.92, alpha: 1)
            let tw = text(liveName(s.names[t]), attrs(players ? 31 : 34, col), x: board + pad, midY: mid, max: nameW - 12)
            if serving { // 1 quả bóng = người giao 1, 2 quả = người giao 2
                for i in 0..<s.server { ball(c, board + pad + tw + 26 + CGFloat(i) * 28, mid) }
            }
            if gamesW > 0 { _ = text("\(s.games[t])", attrs(26, muted), x: scoreX - gamesW / 2, midY: mid, max: gamesW, center: true) }
            _ = text("\(s.scores[t])", attrs(46, .white), x: scoreX + scoreW / 2, midY: mid, max: scoreW, center: true)
        }
        guard let img = c.makeImage() else { return nil }
        return (img, CGSize(width: w, height: h))
    }

    /// Chỉ giờ (khi ẩn bảng điểm): chữ trắng đậm có bóng, vẽ cho khung rộng 1920.
    static func renderClock(_ hms: String, px: CGFloat = 1.5) -> (image: CGImage, size: CGSize)? {
        let sh = NSShadow()
        sh.shadowColor = UIColor(white: 0, alpha: 0.8)
        sh.shadowBlurRadius = 5
        sh.shadowOffset = CGSize(width: 0, height: 2)
        let t = NSAttributedString(string: hms.replacingOccurrences(of: ":", with: " : "), attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 46, weight: .bold), .foregroundColor: UIColor.white, .shadow: sh])
        let w = t.size().width + 20, h = t.size().height + 10
        guard let c = CGContext(data: nil, width: Int(w * px), height: Int(h * px), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: h * px)
        c.scaleBy(x: px, y: -px)
        UIGraphicsPushContext(c)
        defer { UIGraphicsPopContext() }
        t.draw(at: CGPoint(x: 10, y: 5))
        return c.makeImage().map { ($0, CGSize(width: w, height: h)) }
    }

    /// Bảng live không hiện ô trống "—" của đội mới xếp 1 người.
    private static func liveName(_ n: String) -> String {
        n.components(separatedBy: " / ").filter { $0 != ScoreState.empty }.joined(separator: " / ").uppercased()
    }

    private static func ball(_ c: CGContext, _ x: CGFloat, _ y: CGFloat) {
        func dot(_ dx: CGFloat, _ dy: CGFloat, _ r: CGFloat) {
            c.fillEllipse(in: CGRect(x: x + dx - r, y: y + dy - r, width: r * 2, height: r * 2))
        }
        c.setFillColor(CGColor(srgbRed: 0.08, green: 0.43, blue: 0.12, alpha: 1))
        dot(0, 0, 12)
        c.setFillColor(CGColor(srgbRed: 0.18, green: 0.8, blue: 0.25, alpha: 1))
        dot(0, 0, 10.5)
        c.setFillColor(CGColor(srgbRed: 0.06, green: 0.31, blue: 0.09, alpha: 1))
        let holes: [(CGFloat, CGFloat)] = [(-3.8, -3.2), (3.8, -2.6), (0, 3.9), (-4.6, 2.6), (4.4, 3)]
        for (dx, dy) in holes { dot(dx, dy, 1.6) }
    }
}
