import Combine
import SwiftUI
import VarCheckCore

/// Màn CHECK VAR giống Tab 3.98: dải góc trên, hình lớn, thước thời gian dưới, cột nút phải.
struct VarView: View {
    @EnvironmentObject var m: PadModel
    @ObservedObject var r: Replay
    @State private var fracStart: Double?
    @State private var colStart: Double?

    var body: some View {
        GeometryReader { g in
            let W = g.size.width - 20, H = g.size.height - 20
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    AngleStrip()
                        .frame(height: max(70, H * 0.105))
                        .padding(.bottom, 8)
                    ZoomFrame(r: r)
                        .frame(maxHeight: .infinity)
                    handle(H: H)
                    VarTimeline(r: r)
                        .frame(height: H * m.settings.timelineFrac)
                }
                colHandle
                VarColumn(r: r)
                    .frame(width: CGFloat(m.settings.varColW))
            }
            .padding(10)
        }
    }

    /// Mép trái cột nút: kéo để rộng / hẹp (170–520), chạm đúp về mặc định.
    private var colHandle: some View {
        ZStack {
            Color.clear
            Capsule().fill(Color(hex: 0x3A4452)).frame(width: 4, height: 60)
        }
        .frame(width: 16)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { v in
            let s0 = colStart ?? m.settings.varColW
            colStart = s0
            m.settings.varColW = min(520, max(170, s0 - Double(v.translation.width)))
        }.onEnded { _ in colStart = nil })
        .onTapGesture(count: 2) { m.settings.varColW = 250 }
    }

    /// Thanh kéo chia hình VAR và thước thời gian (chạm đúp: về mặc định).
    private func handle(H: CGFloat) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(Color(hex: 0x3A4452)).frame(width: 70, height: 5)
        }
        .frame(height: 20)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { v in
            let s0 = fracStart ?? m.settings.timelineFrac
            fracStart = s0
            m.settings.timelineFrac = min(0.45, max(0.14, s0 - Double(v.translation.height / max(1, H))))
        }.onEnded { _ in fracStart = nil })
        .onTapGesture(count: 2) { m.settings.timelineFrac = 0.245 }
    }
}

/// Ảnh nhỏ các góc lúc bấm VAR: chạm để đổi góc xem.
struct AngleStrip: View {
    @EnvironmentObject var m: PadModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(m.frozen.keys.sorted(), id: \.self) { i in thumb(i) }
            }
        }
    }

    private func thumb(_ i: Int) -> some View {
        let on = m.varCam == i
        let st = m.camStats[i]
        return Button { m.pickVarCam(i) } label: {
            ZStack(alignment: .bottomLeading) {
                Color.black
                if let img = m.snaps[i] {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                }
                Text("\(m.camName(i)) · \(st.height > 0 ? st.height : 1080)p · \(m.frozen[i]?.fps ?? st.fps)fps")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.6))
                if on {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundColor(Theme.accent).padding(4)
                        }
                        Spacer()
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Theme.accent : Theme.stroke, lineWidth: on ? 3 : 1))
            .opacity(on ? 1 : 0.55)
        }
        .buttonStyle(.plain)
    }
}

/// Hình VAR lớn: tên góc, giờ, nút phóng to. Chụm 2 ngón để phóng, kéo để dời, chạm đúp về 1×.
struct ZoomFrame: View {
    @EnvironmentObject var m: PadModel
    @ObservedObject var r: Replay
    @State private var zoom: CGFloat = 1

    var body: some View {
        let v = r.tracks.first?.view
        ZStack {
            Color.black
            if let v { VideoPane(view: v) }
            VStack {
                HStack {
                    Text(m.camName(m.varCam).uppercased())
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
                    Spacer()
                    Text(m.wallClock(r.cursor, ms: false))
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
                }
                Spacer()
                HStack(alignment: .bottom) {
                    if let b = m.bounce(at: r.cursor, frameUs: r.frameUs) { verdict(b) }
                    Spacer()
                    if zoom > 1.01 {
                        Button { v?.resetZoom() } label: { Text("⤢ Vừa màn hình").font(.system(size: 16, weight: .bold)).padding(.horizontal, 14).frame(height: 46) }
                            .foregroundColor(.white)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                    }
                    HStack(spacing: 0) {
                        Button { v?.zoom(by: 1 / 1.25) } label: { Image(systemName: "minus").frame(width: 56, height: 46) }
                            .background(Color(hex: 0x123B3B))
                        Button { v?.resetZoom() } label: { Text(String(format: "%.1f×", zoom)).frame(width: 64, height: 46) }
                        Button { v?.zoom(by: 1.25) } label: { Image(systemName: "plus").frame(width: 56, height: 46) }
                    }
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .background(Color.black.opacity(0.6))
                    .clipShape(Capsule())
                }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onAppear {
            v?.onZoom = { k in zoom = k }
            m.updateBounceDot(r.cursor, frameUs: r.frameUs)
        }
        .onChange(of: r.cursor) { t in m.updateBounceDot(t, frameUs: r.frameUs) }
        .onChange(of: m.phoneBounces.count) { _ in m.updateBounceDot(r.cursor, frameUs: r.frameUs) }
    }

    /// Gợi ý TRONG / NGOÀI / SÁT VẠCH lúc bóng nảy (camera vạch).
    private func verdict(_ b: PadBounce) -> some View {
        let c: Color = b.verdict == "in" ? Color(hex: 0x2ECC71) : b.verdict == "out" ? Theme.varRed : Theme.accent
        let e = abs(b.edgeCm)
        let how = b.edgeCm >= 0 ? String(format: "ngoài mép vạch ~%.1f cm", e) : String(format: "đè lên vạch ~%.1f cm", e)
        return VStack(alignment: .leading, spacing: 2) {
            Text("MÁY GỢI Ý: \(b.title)").font(.system(size: 22, weight: .heavy)).foregroundColor(c)
            Text("\(how) · tin cậy \(b.conf)").font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
            Text("Trọng tài xem hình và quyết định").font(.system(size: 12)).foregroundColor(Theme.muted)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(c, lineWidth: 2))
    }
}

// MARK: - Thước thời gian

struct VarTimeline: View {
    @EnvironmentObject var m: PadModel
    @ObservedObject var r: Replay
    @State private var span: Double = 6
    @State private var dragStart: Int64?
    @State private var spanStart: Double?
    @State private var blink = false
    private let blinkTimer = Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()

    private static let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60]

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { g in
                Canvas { ctx, size in draw(ctx, size) }
                    .contentShape(Rectangle())
                    .gesture(drag(width: g.size.width))
                    .simultaneousGesture(pinch)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: 0x1C2430), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onReceive(blinkTimer) { _ in if m.phoneStrip.contains(where: { $0.state == 1 }) { blink.toggle() } }
    }

    private var header: some View {
        ZStack {
            HStack {
                Text("◀ KÉO ĐỂ TUA · 2 NGÓN: PHÓNG TO / THU NHỎ ▶")
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.muted).lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                Text("xem \(String(format: "%.1f", span)) giây").font(.system(size: 14)).foregroundColor(Theme.muted)
                if !m.phoneStrip.isEmpty {
                    let done = m.phoneStrip.filter { $0.state >= 2 }.count
                    Text(done < m.phoneStrip.count ? "TẢI IPHONE \(done)/\(m.phoneStrip.count)" : "ĐỦ HÌNH IPHONE")
                        .font(.system(size: 14, weight: .bold)).kerning(1)
                        .foregroundColor(done < m.phoneStrip.count ? Theme.accent : Color(hex: 0x2ECC71))
                        .padding(.leading, 12)
                }
            }
            Text(m.wallClock(r.cursor, ms: true))
                .font(.system(size: 20, weight: .heavy).monospacedDigit())
                .foregroundColor(Theme.onAccent)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent))
        }
        .padding(.horizontal, 20)
        .frame(height: 46)
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart == nil { dragStart = r.cursor; r.pause() }
                let us = Double(-v.translation.width) / Double(max(1, width)) * span * 1_000_000
                r.seek((dragStart ?? r.cursor) + Int64(us))
            }
            .onEnded { v in
                // Chạm (không kéo): nhảy tới chỗ chạm
                if abs(v.translation.width) < 3, let d = dragStart {
                    let us = Double(v.location.x - width / 2) / Double(max(1, width)) * span * 1_000_000
                    r.seek(d + Int64(us))
                }
                dragStart = nil
            }
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { k in
                let s0 = spanStart ?? span
                spanStart = s0
                span = min(Double(m.settings.varSeconds) * 1.2, max(0.5, s0 / Double(k)))
            }
            .onEnded { _ in spanStart = nil }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let cur = r.cursor
        let spanUs = span * 1_000_000
        func x(_ t: Int64) -> CGFloat { w / 2 + CGFloat(Double(t - cur) / spanUs) * w }
        let baseY = h - 40
        // Ngoài đoạn đã ghi → tối
        let xs = x(r.startUs), xe = x(r.endUs)
        if xs > 0 { ctx.fill(Path(CGRect(x: 0, y: 0, width: xs, height: h)), with: .color(Color(hex: 0x070A0E))) }
        if xe < w { ctx.fill(Path(CGRect(x: xe, y: 0, width: w - xe, height: h)), with: .color(Color(hex: 0x070A0E))) }
        // Vạch từng khung khi phóng đủ to
        let fu = Double(r.frameUs)
        if fu / spanUs * Double(w) >= 6 {
            var t = cur - Int64(spanUs / 2) - Int64(fu)
            t = r.startUs + (t - r.startUs) / Int64(fu) * Int64(fu)
            var p = Path()
            while x(t) <= w {
                let xx = x(t)
                if t >= r.startUs && t <= r.endUs { p.move(to: CGPoint(x: xx, y: baseY - 10)); p.addLine(to: CGPoint(x: xx, y: baseY)) }
                t += Int64(fu)
            }
            ctx.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 1)
        }
        // Mốc giờ: nhãn cách nhau ≥ ~110 điểm
        let step = Self.steps.first { $0 / span * Double(w) >= 110 } ?? 60
        let stepUs = Int64(step * 1_000_000)
        let from = cur - Int64(spanUs)
        var t = (from + m.clockOffsetUs) / stepUs * stepUs - m.clockOffsetUs
        var major = Path(), minor = Path()
        while x(t) <= w + 50 {
            let xx = x(t)
            major.move(to: CGPoint(x: xx, y: baseY - 22)); major.addLine(to: CGPoint(x: xx, y: baseY))
            for k in 1..<5 {
                let mx = x(t + stepUs * Int64(k) / 5)
                minor.move(to: CGPoint(x: mx, y: baseY - 9)); minor.addLine(to: CGPoint(x: mx, y: baseY))
            }
            let label: String = step < 1 ? String(m.wallClock(t, ms: true).dropLast(2)) : m.wallClock(t, ms: false)
            ctx.draw(Text(label).font(.system(size: 14, weight: .medium).monospacedDigit()).foregroundColor(Theme.text),
                     at: CGPoint(x: xx, y: baseY + 18))
            t += stepUs
        }
        ctx.stroke(minor, with: .color(.white.opacity(0.35)), lineWidth: 1)
        ctx.stroke(major, with: .color(.white.opacity(0.85)), lineWidth: 2)
        var axis = Path()
        axis.move(to: CGPoint(x: 0, y: baseY)); axis.addLine(to: CGPoint(x: w, y: baseY))
        ctx.stroke(axis, with: .color(.white.opacity(0.25)), lineWidth: 1)
        // Tải hình gốc iPhone (như Tab): xám chưa tải · vàng nhấp nháy đang tải · xanh đậm đã tải · xanh sáng đang xem hình iPhone
        let strip = m.phoneStrip
        if !strip.isEmpty {
            func st(_ g: PhoneVarJob.PSeg) -> Int { g.state == 3 && m.varFromPad ? 2 : g.state }
            for g in strip {
                let xa = max(0, x(g.startUs)), xz = min(w, x(g.endUs))
                guard xz > xa else { continue }
                let gap: CGFloat = xz - xa > 4 ? 1 : 0
                let c: Color = st(g) == 1 ? (blink ? Color(hex: 0xF4B740).opacity(0.53) : Color(hex: 0x3A4552).opacity(0.33))
                    : st(g) == 2 ? Color(hex: 0x1E8449).opacity(0.47) : st(g) == 3 ? Color(hex: 0x2ECC71).opacity(0.4) : Color(hex: 0x3A4552).opacity(0.33)
                ctx.fill(Path(CGRect(x: xa + gap, y: baseY - 32, width: xz - xa - 2 * gap, height: 32)), with: .color(c))
            }
            // Thanh tổng cả đoạn VAR: khung trắng = phần đang hiện trên thước, vạch vàng = con trỏ
            let oL: CGFloat = 14, oR = w - 14, oT: CGFloat = 8, oB: CGFloat = 20
            let aUs = min(r.startUs, strip[0].startUs), zUs = max(r.endUs, strip[strip.count - 1].endUs)
            if zUs > aUs {
                func ox(_ t: Int64) -> CGFloat { oL + (oR - oL) * CGFloat(Double(t - aUs) / Double(zUs - aUs)) }
                ctx.fill(Path(roundedRect: CGRect(x: oL, y: oT, width: oR - oL, height: oB - oT), cornerRadius: 3), with: .color(Color(hex: 0x070A0E)))
                for g in strip {
                    let c: Color = st(g) == 1 ? (blink ? Theme.accent : Color(hex: 0x3A4552)) : st(g) == 2 ? Color(hex: 0x1E8449)
                        : st(g) == 3 ? Color(hex: 0x2ECC71) : Color(hex: 0x3A4552)
                    let a0 = ox(g.startUs), z0 = max(ox(g.endUs), a0 + 1)
                    ctx.fill(Path(CGRect(x: a0, y: oT + 1, width: z0 - a0, height: oB - oT - 2)), with: .color(c))
                }
                let wa = min(oR, max(oL, ox(cur - Int64(spanUs / 2)))), wz = min(oR, max(oL, ox(cur + Int64(spanUs / 2))))
                ctx.stroke(Path(CGRect(x: wa, y: oT - 2, width: max(wz - wa, 3), height: oB - oT + 4)), with: .color(.white), lineWidth: 1.5)
                let cx0 = min(oR, max(oL, ox(cur)))
                var cl = Path()
                cl.move(to: CGPoint(x: cx0, y: oT - 4)); cl.addLine(to: CGPoint(x: cx0, y: oB + 4))
                ctx.stroke(cl, with: .color(Theme.accent), lineWidth: 3)
            }
        }
        // Camera vạch: các lần bóng nảy (xanh = trong, đỏ = ngoài, vàng = sát vạch)
        for b in m.varBounces {
            let xx = x(b.us)
            guard xx >= -8 && xx <= w + 8 else { continue }
            let c: Color = b.verdict == "in" ? Color(hex: 0x2ECC71) : b.verdict == "out" ? Theme.varRed : Theme.accent
            var d = Path()
            d.move(to: CGPoint(x: xx, y: baseY - 52)); d.addLine(to: CGPoint(x: xx + 7, y: baseY - 44))
            d.addLine(to: CGPoint(x: xx, y: baseY - 36)); d.addLine(to: CGPoint(x: xx - 7, y: baseY - 44)); d.closeSubpath()
            ctx.fill(d, with: .color(c))
            var l = Path()
            l.move(to: CGPoint(x: xx, y: baseY - 36)); l.addLine(to: CGPoint(x: xx, y: baseY))
            ctx.stroke(l, with: .color(c.opacity(0.6)), lineWidth: 1.5)
        }
        // Dấu đã đánh
        for mk in m.marks where mk >= r.startUs - 2_000_000 && mk <= r.endUs + 2_000_000 {
            let xx = x(mk)
            guard xx >= 0 && xx <= w else { continue }
            var f = Path()
            f.move(to: CGPoint(x: xx, y: 28)); f.addLine(to: CGPoint(x: xx, y: baseY))
            ctx.stroke(f, with: .color(Theme.varRed), lineWidth: 2)
            ctx.fill(Path(CGRect(x: xx, y: 28, width: 16, height: 11)), with: .color(Theme.varRed))
        }
        // Kim giữa
        var needle = Path()
        needle.move(to: CGPoint(x: w / 2, y: 0)); needle.addLine(to: CGPoint(x: w / 2, y: h))
        ctx.stroke(needle, with: .color(Theme.accent), lineWidth: 3)
    }
}

// MARK: - Cột nút phải

struct VarColumn: View {
    @EnvironmentObject var m: PadModel
    @ObservedObject var r: Replay

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { m.closeVar() } label: {
                    Text("◀ Trực tiếp").font(.system(size: 22, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.6)
                }
                .buttonStyle(BoxButton(fill: Theme.liveRed, stroke: Theme.liveRed, text: .white, radius: 14, height: 64))
                Button { m.repairVar() } label: { Text("🛠").font(.system(size: 24)) }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 14, height: 64, wide: false, pad: 12))
                    .accessibilityLabel("Gỡ lỗi VAR…")
            }
            sourceButton
            if m.varLine != nil || !m.varBounces.isEmpty {
                HStack(spacing: 8) {
                    Button { m.jumpBounce(-1) } label: { Text("◀ Nảy").font(.system(size: 17, weight: .bold)) }
                        .buttonStyle(BoxButton.control(48))
                    Button { m.jumpBounce(1) } label: { Text("Nảy ▶").font(.system(size: 17, weight: .bold)) }
                        .buttonStyle(BoxButton.control(48))
                    Button { m.showLine.toggle() } label: { Text("📏").font(.system(size: 20)) }
                        .buttonStyle(BoxButton(fill: m.showLine ? Theme.accentDark : Theme.surface2, radius: 12, height: 48, wide: false, pad: 10))
                        .accessibilityLabel(m.showLine ? "Ẩn vạch" : "Hiện vạch")
                }
                Text(m.varBounces.isEmpty ? "Chưa thấy lần nảy nào gần vạch" : "\(m.varBounces.count) lần nảy gần vạch")
                    .font(.system(size: 13)).foregroundColor(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("TỐC ĐỘ").font(.system(size: 14, weight: .bold)).foregroundColor(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 8) { ForEach([0.02, 0.05, 0.1, 0.25, 0.5], id: \.self) { speed($0) } }
                VStack(spacing: 8) { ForEach([1.0, 1.5, 2, 3], id: \.self) { speed($0) } }
            }
            Spacer(minLength: 6)
            Text("LÙI NHANH (KHUNG)").font(.system(size: 14, weight: .bold)).foregroundColor(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                ForEach([10, 20, 30], id: \.self) { n in
                    Button("−\(n)") { r.pause(); r.skipFrames(-n) }
                        .font(.system(size: 20, weight: .bold))
                        .buttonStyle(BoxButton.control(52))
                }
            }
            HStack(spacing: 8) {
                Button { r.pause(); r.step(-1) } label: { Text("◀ 1 khung").font(.system(size: 18, weight: .bold)) }
                    .buttonStyle(BoxButton.control(56))
                Button { r.pause(); r.step(1) } label: { Text("1 khung ▶").font(.system(size: 18, weight: .bold)) }
                    .buttonStyle(BoxButton.control(56))
            }
            Button { r.toggle() } label: {
                Image(systemName: r.playing ? "pause.fill" : "play.fill").font(.system(size: 30, weight: .heavy))
            }
            .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 16, height: 72))
        }
    }

    /// Nút nguồn VAR như Tab: xám = iPhone chưa sẵn sàng · xanh = đang xem VAR iPhone · vàng = đang xem VAR iPad.
    private var sourceButton: some View {
        let has = m.hasPhoneVar
        let text = !has ? "📱 VAR iPhone chưa sẵn sàng · đang xem VAR iPad" : m.varFromPad ? "💾 Đang xem VAR iPad · chạm: iPhone" : "📱 VAR iPhone · chạm: lấy VAR iPad"
        let fg: Color = !has ? Color(hex: 0x9AA4AE) : m.varFromPad ? .black : .white
        let bg: Color = !has ? Color(hex: 0x1A1F26) : m.varFromPad ? Theme.accent : Color(hex: 0x1B2A22)
        let st: Color = !has ? Color(hex: 0x3A4552) : m.varFromPad ? Theme.accent : Color(hex: 0x2ECC71)
        return Button { m.toggleVarSource() } label: {
            Text(text).multilineTextAlignment(.center)
            .font(.system(size: 15, weight: .semibold))
            .padding(.vertical, 8)
        }
        .buttonStyle(BoxButton(fill: bg, stroke: st, text: fg, radius: 12))
    }

    private func speed(_ s: Double) -> some View {
        let on = abs(m.settings.varSpeed - s) < 0.001
        return Button(String(format: "%g", s)) { m.setSpeed(s) }
            .font(.system(size: 17, weight: .semibold))
            .buttonStyle(BoxButton(fill: on ? Theme.accentDark : Theme.surface2, stroke: on ? Theme.accentDark : Theme.surface2,
                                   text: on ? Theme.accent : Theme.text, radius: 14, height: 44))
    }
}
