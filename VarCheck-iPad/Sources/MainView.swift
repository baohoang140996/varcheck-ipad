import SwiftUI
import UIKit
import VarCheckCore

@main
struct VarCheckPadApp: App {
    @StateObject private var m = PadModel()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(m)
                .onAppear { m.start() }
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var m: PadModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let r = m.replay {
                VarView(r: r)
            } else {
                MainView()
            }
            if let t = m.toast {
                VStack {
                    Spacer()
                    Text(t)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Theme.text)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .card(Theme.surface2, radius: 12)
                        .padding(.bottom, 30)
                }
                .allowsHitTesting(false)
            }
        }
        .alert("VarCheck", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(m.message ?? "")
        }
        .sheet(isPresented: $m.showAdd) { CameraDialog(index: nil).environmentObject(m) }
    }
}

func mmss(_ s: Int) -> String { "\(s / 60):" + String(format: "%02d", s % 60) }

// MARK: - Màn chính (bố cục "bàn trộn" của Tab)

struct MainView: View {
    @EnvironmentObject var m: PadModel
    @State private var splitStart: Double?
    @State private var rightStart: Double?
    @State private var showLive = false
    @State private var showSettings = false
    @State private var showMarks = false
    @State private var control: CamRef?
    @State private var edit: CamRef?

    var body: some View {
        GeometryReader { g in
            let W = g.size.width - 20, H = g.size.height - 20
            Group {
                if m.progFull {
                    FullProgram(onLive: { showLive = true })
                } else {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            ProgramView(onLive: { showLive = true })
                                .frame(height: m.settings.hideCams ? max(120, H - 68) : max(120, (H - 18) * m.settings.split))
                            if m.settings.hideCams { Spacer(minLength: 8) } else { splitHandle(colH: H) }
                            TilesRow(control: $control, edit: $edit)
                                .frame(height: m.settings.hideCams ? 50 : nil)
                                .frame(maxHeight: m.settings.hideCams ? 50 : .infinity)
                        }
                        edgeHandle(W: W)
                        RightColumn(onSettings: { showSettings = true }, onMarks: { showMarks = true })
                            .frame(width: W * m.settings.rightFrac)
                    }
                }
            }
            .padding(10)
        }
        .sheet(isPresented: $showLive) { LiveSheet().environmentObject(m) }
        .sheet(isPresented: $showSettings) { SettingsSheet().environmentObject(m) }
        .sheet(isPresented: $showMarks) { MarksSheet().environmentObject(m) }
        .fullScreenCover(item: $control) { c in
            PhonePanel(model: m, index: c.id, onEdit: {
                control = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { edit = c }
            }, onClose: { control = nil })
        }
        .sheet(item: $edit) { c in CameraDialog(index: c.id).environmentObject(m) }
    }

    /// Thanh kéo giữa ô PROGRAM và hàng camera (chạm đúp: về mặc định).
    private func splitHandle(colH: CGFloat) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(Color.white.opacity(0.4)).frame(width: 72, height: 5)
        }
        .frame(height: 18)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { v in
            let s0 = splitStart ?? m.settings.split
            splitStart = s0
            m.settings.split = min(0.88, max(0.35, s0 + Double(v.translation.height / max(1, colH))))
        }.onEnded { _ in splitStart = nil })
        .onTapGesture(count: 2) { m.settings.split = 0.70 }
    }

    /// Mép kéo cột phải.
    private func edgeHandle(W: CGFloat) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(Color(hex: 0x3A4452)).frame(width: 4, height: 60)
        }
        .frame(width: 16)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { v in
            let s0 = rightStart ?? m.settings.rightFrac
            rightStart = s0
            m.settings.rightFrac = min(0.34, max(0.17, s0 - Double(v.translation.width / max(1, W))))
        }.onEnded { _ in rightStart = nil })
        .onTapGesture(count: 2) { m.settings.rightFrac = 0.225 }
    }
}

struct CamRef: Identifiable { let id: Int }

/// Chữ khoảng VAR như Tab: 60 giây / 2 phút / 5 phút.
func varSpan(_ s: Int) -> String { s < 120 ? "\(s) giây" : "\(s / 60) phút" }

// MARK: Ô PROGRAM

struct ProgramView: View {
    @EnvironmentObject var m: PadModel
    var onLive: () -> Void
    var full = false

    var body: some View {
        ZStack {
            Color.black
            if m.settings.hideCams && !full {
                Text("Đang ẩn hình camera (live vẫn chạy)").foregroundColor(Theme.muted)
            } else {
                VideoPane(view: m.programView)
            }
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    LiveBar(onLive: onLive)
                    Spacer()
                    if !full {
                        HStack(spacing: 8) {
                            Button { m.settings.hideCams.toggle() } label: {
                                Text(m.settings.hideCams ? "Hiện camera" : "Ẩn camera").font(.system(size: 15, weight: .semibold))
                            }
                            .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.7), stroke: Color.white.opacity(0.2), radius: 18, height: 38, wide: false, pad: 14))
                            Button { m.progFull = true } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 17, weight: .bold))
                            }
                            .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.7), stroke: Color.white.opacity(0.2), radius: 18, height: 38, wide: false, pad: 12))
                            .accessibilityLabel("Phóng to màn hình PROGRAM")
                        }
                    }
                }
            }
            .padding(10)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Thanh live góc dưới trái hình PROGRAM: nút live, ⚙ Live tổng, nhiệt độ máy.
struct LiveBar: View {
    @EnvironmentObject var m: PadModel
    var onLive: () -> Void
    @State private var confirmStop = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: tapLive) { Text(liveText).font(.system(size: 15, weight: .bold)).lineLimit(1) }
                .buttonStyle(BoxButton(fill: m.isLive ? Theme.surface2 : Theme.liveRed, stroke: m.isLive ? Theme.stroke : Theme.liveRed,
                                       text: .white, radius: 12, height: 36, wide: false, pad: 12))
            Button(action: onLive) { Text("⚙ Live tổng").font(.system(size: 15, weight: .semibold)).lineLimit(1) }
                .buttonStyle(BoxButton(fill: .clear, stroke: .clear, radius: 12, height: 36, wide: false, pad: 8))
            heat.font(.system(size: 14, weight: .semibold).monospacedDigit()).lineLimit(1).padding(.trailing, 8)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x0A0D12).opacity(0.8)))
        .alert("Dừng live Live tổng?", isPresented: $confirmStop) {
            Button("Dừng live", role: .destructive) { m.stopLive() }
            Button("Tiếp tục live", role: .cancel) {}
        } message: {
            Text("Buổi live của camera này sẽ kết thúc. Camera còn lại và việc check VAR không bị ảnh hưởng.")
        }
    }

    private var liveText: String {
        if let l = m.live { return l.onAir ? "■ Dừng live" : "◌ Đang tạo… \(l.seconds)s" }
        switch m.settings.destination {
        case .facebook: return "● Live giải"
        case .youtube: return "● Live tập"
        case .custom: return "● Live giải · RTMP"
        }
    }

    private func tapLive() {
        if m.isLive {
            guard Date().timeIntervalSince(m.liveAt) > 4 else { return }
            confirmStop = true
        } else if m.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onLive()
        } else {
            m.goLive()
        }
    }

    private var heat: Text {
        guard !m.setCams.isEmpty else { return Text("Chưa có camera").foregroundColor(Theme.muted) }
        let (tip, c): (String, Color) = {
            switch m.thermal {
            case .critical: return (" · SẮP TẮT, quạt ngay!", Color(hex: 0xFF6B70))
            case .serious: return (" · nóng, quạt + che nắng", Color(hex: 0xFF8A3D))
            case .fair: return (m.setCams.count > 2 ? " · ấm, nên ẩn camera" : " · ấm, nên quạt", Theme.warn)
            default: return (" · mát", Theme.ok)
            }
        }()
        return Text("iPad").foregroundColor(Theme.text) + Text(tip).foregroundColor(c)
    }
}

/// PROGRAM toàn màn hình: thanh nút góc dưới phải (🏓, 1′ 2′ 5′, CHECK VAR, thu nhỏ).
struct FullProgram: View {
    @EnvironmentObject var m: PadModel
    var onLive: () -> Void
    @State private var score = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ProgramView(onLive: onLive, full: true)
            VStack(alignment: .trailing, spacing: 10) {
                if score {
                    ScoreBox().frame(width: 300)
                }
                HStack(spacing: 8) {
                    Button(score ? "🏓  ▼" : "🏓  ▲") { score.toggle() }
                        .font(.system(size: 16, weight: .bold))
                        .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.8), stroke: Color.white.opacity(0.2), radius: 18, height: 40, wide: false, pad: 12))
                    BufferPicker(height: 40)
                    Button("CHECK VAR") { m.openVar() }
                        .font(.system(size: 17, weight: .heavy))
                        .buttonStyle(BoxButton(fill: Theme.varRed, stroke: Theme.varRed, text: .white, radius: 14, height: 40, wide: false, pad: 16))
                    Button { m.progFull = false } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 17, weight: .bold))
                    }
                    .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.8), stroke: Color.white.opacity(0.2), radius: 18, height: 40, wide: false, pad: 12))
                    .accessibilityLabel("Thu nhỏ màn hình PROGRAM")
                }
            }
            .padding(.trailing, 14).padding(.bottom, 14)
        }
    }
}

/// Chọn khoảng CHECK VAR: 1′ 2′ 5′.
struct BufferPicker: View {
    @EnvironmentObject var m: PadModel
    var height: CGFloat = 40

    var body: some View {
        HStack(spacing: 0) {
            ForEach([60, 120, 300], id: \.self) { s in
                let on = m.settings.varSeconds == s
                Button("\(s / 60)′") { m.settings.varSeconds = s }
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(on ? Theme.onAccent : Theme.text)
                    .frame(minWidth: 44, minHeight: height)
                    .background(on ? Theme.accent : Color.clear)
            }
        }
        .background(Theme.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke, lineWidth: 1))
    }
}

// MARK: Hàng camera

struct TilesRow: View {
    @EnvironmentObject var m: PadModel
    @Binding var control: CamRef?
    @Binding var edit: CamRef?

    var body: some View {
        GeometryReader { g in
            let n = m.setCams.count
            let tileW = max(g.size.width / CGFloat(max(4, n)) - 8, 130)
            if m.setCams.isEmpty {
                VStack(spacing: 6) {
                    Text("Chưa có camera").font(.system(size: 22, weight: .bold)).foregroundColor(Theme.text)
                    Text("Bấm “＋” ở góc phải trên, chọn iPhone đang mở app VAR Cam (hoặc nhập IP camera).")
                        .foregroundColor(Theme.muted).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(m.setCams, id: \.self) { i in
                            CameraTile(i: i, onControl: { control = CamRef(id: i) }, onEdit: { edit = CamRef(id: i) })
                                .frame(width: tileW, height: g.size.height)
                        }
                    }
                }
            }
        }
    }
}

struct CameraTile: View {
    @EnvironmentObject var m: PadModel
    let i: Int
    var onControl: () -> Void
    var onEdit: () -> Void
    @State private var askOnAir = false
    @State private var lastOne = false

    var body: some View {
        let st = m.camStats[i]
        let cfg = m.settings.cams[i]
        let onAir = m.active == i && !cfg.varOnly && st.live
        Group {
            if m.settings.hideCams { cover(st) } else { full(st, cfg) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(onAir ? Theme.liveRed : Theme.stroke, lineWidth: onAir ? 4 : 1))
        .alert("\(m.camName(i)) đang TRÊN SÓNG", isPresented: $askOnAir) {
            Button("Chuyển") { m.setVarOnly(i, true) }
            Button("Thôi", role: .cancel) {}
        } message: {
            Text("Chuyển sang Chỉ Check VAR thì live sẽ tự chuyển qua camera khác. Camera này vẫn ghi hình để xem lại VAR.")
        }
        .alert("Không còn camera lên sóng", isPresented: $lastOne) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(m.camName(i)) là camera cuối cùng được lên sóng. Hãy để ít nhất 1 camera lên sóng.")
        }
    }

    private func full(_ st: Camera.Stats, _ cfg: CamConfig) -> some View {
        let z = m.tileZoom[i]
        return ZStack(alignment: .top) {
            Color.black
            VideoPane(view: m.tileViews[i])
            LinearGradient(colors: [Color.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 64)
                .allowsHitTesting(false)
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.camName(i).uppercased()).font(.system(size: 14, weight: .heavy)).lineLimit(1)
                    if st.live {
                        Text("● \(st.height)p\(st.fps)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Theme.ok).lineLimit(1)
                    }
                }
                .foregroundColor(Theme.text)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x0A0D12).opacity(0.6)))
                .allowsHitTesting(false)
                Spacer(minLength: 0)
                if z > 1.01 {
                    Text(String(format: "%.1f×", z)).font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundColor(.white)
                        .allowsHitTesting(false)
                    small("⤢ Vừa màn hình") { m.tileViews[i].resetZoom() }
                }
                if cfg.isIphone && st.live {
                    small("🎛", action: onControl).accessibilityLabel("Điều khiển iPhone")
                }
                Button(action: toggleVar) {
                    Text(cfg.varOnly ? "🔍 VAR" : "📡").font(.system(size: cfg.varOnly ? 13 : 15, weight: .heavy))
                }
                .buttonStyle(BoxButton(fill: cfg.varOnly ? Theme.warn : Color(hex: 0x0A0D12).opacity(0.6), stroke: .clear,
                                       text: cfg.varOnly ? Theme.onAccent : .white, radius: 15, height: 30, wide: false, pad: 8))
                if !(cfg.isIphone && st.live) { small("⚙", action: onEdit) }
            }
            .padding(6)
            if !st.live {
                VStack(spacing: 8) {
                    Spacer()
                    if st.waiting || st.searching {
                        Button(st.searching ? "Đang dò…" : "Dò lại") { m.retry(i) }
                            .font(.system(size: 15, weight: .bold))
                            .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.7), stroke: .clear, text: Theme.accent, radius: 16, height: 34, wide: false, pad: 16))
                    }
                    Text(st.state).font(.system(size: 13)).foregroundColor(Theme.muted).multilineTextAlignment(.center).lineLimit(3)
                        .allowsHitTesting(false)
                    Spacer()
                }
                .padding(.horizontal, 8)
            }
        }
    }

    /// Ẩn camera: ô nhỏ chỉ có tên + tình trạng, chạm = dò lại / lên sóng.
    private func cover(_ st: Camera.Stats) -> some View {
        Button {
            if st.live { m.cut(i) } else { m.retry(i) }
        } label: {
            VStack(spacing: 1) {
                Text(m.camName(i).uppercased()).font(.system(size: 13, weight: .heavy)).lineLimit(1)
                Text(st.live ? "● Đã nối" : st.searching ? "Đang dò…" : st.waiting ? "Mất · chạm để dò" : "Đang kết nối…")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(st.live ? Theme.ok : Theme.muted)
            }
            .foregroundColor(Theme.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x10161E))
        }
        .buttonStyle(.plain)
    }

    private func small(_ t: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(t).font(.system(size: 14, weight: .bold)).lineLimit(1) }
            .buttonStyle(BoxButton(fill: Color(hex: 0x0A0D12).opacity(0.6), stroke: .clear, text: .white, radius: 15, height: 30, wide: false, pad: 8))
    }

    private func toggleVar() {
        let cfg = m.settings.cams[i]
        if cfg.varOnly { m.setVarOnly(i, false); return }
        let others = m.setCams.filter { $0 != i && !m.settings.cams[$0].varOnly }
        if others.isEmpty { lastOne = true; return }
        if m.active == i && m.camStats[i].live { askOnAir = true; return }
        m.setVarOnly(i, true)
    }
}

// MARK: Cột phải

struct RightColumn: View {
    @EnvironmentObject var m: PadModel
    var onSettings: () -> Void
    var onMarks: () -> Void

    var body: some View {
        GeometryReader { g in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        BufferPicker(height: 44)
                        Spacer(minLength: 0)
                        Button { m.showAdd = true } label: { Text("＋").font(.system(size: 24, weight: .bold)) }
                            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 44, wide: false, pad: 12))
                    }
                    Button { m.openVar() } label: {
                        VStack(spacing: 2) {
                            Text("CHECK VAR").font(.system(size: 27, weight: .heavy))
                            Text(sub).font(.system(size: 14, weight: .semibold).monospacedDigit()).opacity(0.9)
                        }
                    }
                    .buttonStyle(BoxButton(fill: Theme.varRed, stroke: Theme.varRed, text: .white, radius: 16, height: 84))
                    HStack(spacing: 8) {
                        Button(action: onSettings) {
                            VStack(spacing: 2) { Text("⚙").font(.system(size: 22)); Text("Cài đặt").font(.system(size: 15, weight: .semibold)) }
                        }
                        .buttonStyle(BoxButton(fill: Theme.surface2, radius: 14, height: 64))
                        VStack(spacing: 2) { Text("🔖").font(.system(size: 22)); Text("ĐÁNH DẤU").font(.system(size: 15, weight: .bold)) }
                            .foregroundColor(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .card(Theme.surface2, radius: 14)
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                            .onTapGesture { m.mark() }
                            .onLongPressGesture(minimumDuration: 0.5) { onMarks() }
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Spacer()
                        Button(m.settings.scoreOpen ? "🏓  ▲" : "🏓  ▼") { m.settings.scoreOpen.toggle() }
                            .font(.system(size: 16, weight: .bold))
                            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 18, height: 36, wide: false, pad: 14))
                            .accessibilityLabel("Mở / ẩn bấm điểm")
                    }
                    if m.settings.scoreOpen { ScoreBox() }
                }
                .frame(minHeight: g.size.height)
            }
        }
    }

    private var sub: String {
        let need = m.settings.varSeconds, have = m.recorded
        return have >= need ? "xem lại \(varSpan(need))" : "mới có \(mmss(have)) / \(varSpan(need))"
    }
}
