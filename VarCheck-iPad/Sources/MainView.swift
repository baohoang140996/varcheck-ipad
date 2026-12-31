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
        .sheet(isPresented: $m.showAdd) { AddCameraSheet().environmentObject(m) }
    }
}

func mmss(_ s: Int) -> String { "\(s / 60):" + String(format: "%02d", s % 60) }

// MARK: - Màn chính

struct MainView: View {
    @EnvironmentObject var m: PadModel
    @State private var splitStart: Double?
    @State private var rightStart: Double?
    @State private var showLive = false
    @State private var showSettings = false
    @State private var control: CamRef?
    @State private var edit: CamRef?

    var body: some View {
        GeometryReader { g in
            let W = g.size.width - 20, H = g.size.height - 20
            Group {
                if m.progFull {
                    ProgramView(onLive: { showLive = true }, onFull: { m.progFull = false })
                } else {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            ProgramView(onLive: { showLive = true }, onFull: { m.progFull = true })
                                .frame(height: max(120, (H - 18) * m.settings.split))
                            splitHandle(colH: H)
                            TilesRow(control: $control)
                                .frame(maxHeight: .infinity)
                        }
                        edgeHandle(W: W)
                        RightColumn(onSettings: { showSettings = true })
                            .frame(width: W * m.settings.rightFrac)
                    }
                }
            }
            .padding(10)
        }
        .sheet(isPresented: $showLive) { LiveSheet().environmentObject(m) }
        .sheet(isPresented: $showSettings) { SettingsSheet().environmentObject(m) }
        .fullScreenCover(item: $control) { c in
            PhonePanel(model: m, index: c.id, onEdit: {
                control = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { edit = c }
            }, onClose: { control = nil })
        }
        .sheet(item: $edit) { c in CameraSheet(i: c.id).environmentObject(m) }
    }

    /// Thanh kéo lên / xuống giữa ô lớn và hàng camera (chạm đúp: về mặc định).
    private func splitHandle(colH: CGFloat) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(Color(hex: 0x3A4452)).frame(width: 70, height: 5)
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

// MARK: Ô lớn (PROGRAM)

struct ProgramView: View {
    @EnvironmentObject var m: PadModel
    var onLive: () -> Void
    var onFull: () -> Void
    @State private var confirmStop = false

    var body: some View {
        ZStack {
            Color.black
            if m.settings.hideCams {
                Text("Đang ẩn hình camera (live vẫn chạy)").foregroundColor(Theme.muted)
            } else {
                VideoPane(view: m.programView)
            }
            VStack {
                HStack {
                    Spacer()
                    if m.isLive { liveBadge }
                }
                Spacer()
                HStack(alignment: .bottom) {
                    livePill
                    Spacer()
                    viewPill
                }
            }
            .padding(12)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: 0x1C2430), lineWidth: 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog("Dừng live?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Dừng live", role: .destructive) { m.stopLive() }
            Button("Tiếp tục live", role: .cancel) {}
        }
    }

    private var liveBadge: some View {
        Text("● LIVE")
            .font(.system(size: 16, weight: .heavy))
            .foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.liveRed))
    }

    private var livePill: some View {
        HStack(spacing: 8) {
            if m.isLive {
                Button { confirmStop = true } label: {
                    Text("■ Dừng live").font(.system(size: 16, weight: .bold))
                }
                .buttonStyle(BoxButton(fill: Theme.liveRed, stroke: Theme.liveRed, text: .white, radius: 18, height: 36, wide: false, pad: 14))
                if let l = m.live {
                    Text("\(l.onAir ? "\(l.sentFps) kh/s · " + String(format: "%.1f Mb", l.mbps) : l.state) · \(mmss(l.seconds))")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.text)
                }
            } else {
                Button(action: onLive) {
                    Text(m.settings.destination == .facebook ? "● Live giải" : m.settings.destination == .youtube ? "● Live tập" : "● Live RTMP")
                        .font(.system(size: 16, weight: .bold))
                }
                .buttonStyle(BoxButton(fill: Theme.liveRed, stroke: Theme.liveRed, text: .white, radius: 18, height: 36, wide: false, pad: 14))
                Button(action: onLive) {
                    HStack(spacing: 4) { Image(systemName: "gearshape.fill"); Text("Live tổng") }.font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(BoxButton(fill: Color.black.opacity(0.55), stroke: Theme.stroke, radius: 18, height: 36, wide: false, pad: 12))
            }
        }
        .padding(6)
        .background(Capsule().fill(Color.black.opacity(0.45)))
    }

    private var viewPill: some View {
        HStack(spacing: 8) {
            Button { m.settings.hideCams.toggle() } label: {
                Text(m.settings.hideCams ? "Hiện camera" : "Ẩn camera").font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(BoxButton(fill: Color.black.opacity(0.55), stroke: Theme.stroke, radius: 18, height: 36, wide: false, pad: 12))
            Button(action: onFull) {
                Image(systemName: m.progFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 16, weight: .bold))
            }
            .buttonStyle(BoxButton(fill: Color.black.opacity(0.55), stroke: Theme.stroke, radius: 18, height: 36, wide: false, pad: 12))
        }
    }
}

// MARK: Hàng camera

struct TilesRow: View {
    @EnvironmentObject var m: PadModel
    @Binding var control: CamRef?

    var body: some View {
        GeometryReader { g in
            let byH = (g.size.height - 44) * 16 / 9
            let tileW = max((g.size.width - 30) / 4, min(byH, (g.size.width - 10) / 2))
            if m.setCams.isEmpty {
                VStack(spacing: 6) {
                    Text("Chưa có camera").font(.system(size: 22, weight: .bold)).foregroundColor(Theme.text)
                    Text("Mở app VAR Cam trên iPhone (cùng mạng), rồi bấm ＋ ở góc phải trên.")
                        .foregroundColor(Theme.muted).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(m.setCams, id: \.self) { i in
                            CameraTile(i: i, n: (m.setCams.firstIndex(of: i) ?? 0) + 1, onControl: { control = CamRef(id: i) })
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
    let n: Int
    var onControl: () -> Void

    var body: some View {
        let st = m.camStats[i]
        let cfg = m.settings.cams[i]
        let onAir = m.active == i && !cfg.varOnly
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(n). \(m.camName(i).uppercased())")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                if st.live {
                    Text("● \(st.height)p\(st.fps)").font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.ok).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: onControl) { Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .semibold)) }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 15, height: 30, wide: false, pad: 9))
                Button { m.setVarOnly(i, !cfg.varOnly) } label: {
                    if cfg.varOnly {
                        HStack(spacing: 3) { Image(systemName: "magnifyingglass"); Text("VAR") }.font(.system(size: 13, weight: .heavy))
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 14, weight: .semibold))
                    }
                }
                .buttonStyle(BoxButton(fill: cfg.varOnly ? Theme.varRed : Theme.surface2, stroke: cfg.varOnly ? Theme.varRed : Theme.stroke,
                                       text: cfg.varOnly ? .white : Theme.text, radius: 15, height: 30, wide: false, pad: 9))
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .contentShape(Rectangle())
            .onTapGesture { m.cut(i) }
            ZStack {
                Color.black
                if !m.settings.hideCams { VideoPane(view: m.tileViews[i]) }
                if !st.live {
                    VStack(spacing: 8) {
                        Text(st.state).font(.system(size: 14)).foregroundColor(Theme.muted).multilineTextAlignment(.center)
                        if st.waiting {
                            Button("Dò lại") { m.retry(i) }
                                .buttonStyle(BoxButton(fill: Theme.surface2, radius: 14, height: 32, wide: false, pad: 14))
                        }
                    }
                    .padding(8)
                }
                if cfg.varOnly {
                    VStack {
                        Spacer()
                        Text("CHỈ CHECK VAR").font(.system(size: 12, weight: .heavy)).foregroundColor(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Theme.varRed.opacity(0.85)))
                            .padding(6)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .bottom], 6)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(onAir ? Theme.varRed : Theme.stroke, lineWidth: onAir ? 4 : 1))
    }
}

// MARK: Cột phải

struct RightColumn: View {
    @EnvironmentObject var m: PadModel
    var onSettings: () -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach([60, 120, 300], id: \.self) { s in
                        Button("\(s / 60)′") { m.settings.varSeconds = s }
                            .font(.system(size: 17, weight: .bold))
                            .buttonStyle(BoxButton.segment(m.settings.varSeconds == s, height: 40))
                    }
                    Button { m.showAdd = true } label: { Image(systemName: "plus").font(.system(size: 20, weight: .bold)) }
                        .buttonStyle(BoxButton(fill: Theme.surface2, radius: 20, height: 40, wide: false, pad: 12))
                }
                Button { m.openVar() } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").font(.system(size: 24, weight: .heavy))
                            Text("CHECK VAR").font(.system(size: 26, weight: .heavy))
                        }
                        Text("mới có \(mmss(min(m.recorded, m.settings.varSeconds))) / \(m.settings.varSeconds) giây")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .opacity(0.85)
                    }
                }
                .buttonStyle(BoxButton(fill: Theme.varRed, stroke: Theme.varRed, text: .white, radius: 16, height: 96))
                HStack(spacing: 8) {
                    Button(action: onSettings) {
                        HStack(spacing: 5) { Image(systemName: "gearshape.fill"); Text("Cài đặt") }.font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 14, height: 48))
                    Button { m.mark() } label: {
                        HStack(spacing: 5) { Image(systemName: "bookmark.fill"); Text("ĐÁNH DẤU") }.font(.system(size: 16, weight: .bold))
                    }
                    .buttonStyle(BoxButton(fill: Theme.accentDark, stroke: Theme.accent, text: Theme.accent, radius: 14, height: 48))
                }
                Button { m.settings.scoreOpen.toggle() } label: {
                    HStack {
                        Image(systemName: "sportscourt.fill")
                        Text("Tính điểm")
                        Spacer()
                        Image(systemName: m.settings.scoreOpen ? "chevron.up" : "chevron.down")
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.horizontal, 6)
                }
                .buttonStyle(BoxButton(fill: Theme.surface, radius: 14, height: 44))
                if m.settings.scoreOpen { ScoreBox() }
            }
            .padding(.bottom, 10)
        }
    }
}
