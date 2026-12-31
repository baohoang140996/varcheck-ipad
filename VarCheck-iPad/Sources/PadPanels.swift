import SwiftUI
import VarCheckCore

// MARK: - Khung tính điểm (cột phải)

struct ScoreBox: View {
    @EnvironmentObject var m: PadModel
    @State private var confirmNewMatch = false

    var body: some View {
        let s = m.settings.score
        VStack(spacing: 8) {
            CourtView()
                .frame(height: 120)
            ForEach(0..<2, id: \.self) { t in teamRow(t, s) }
            serveRow(s)
            HStack(spacing: 6) {
                foot("Hoàn tác", enabled: m.canUndo) { m.undoScore() }
                foot("Ván mới", enabled: s.gameWinner != nil && s.matchWinner == nil) { m.score { $0.newGame() } }
                foot("Trận mới") { confirmNewMatch = true }
                foot("Đổi sân") { m.score { $0.team0OnLeft.toggle() } }
            }
        }
        .padding(10)
        .card(Theme.surface, radius: 14)
        .confirmationDialog("Bắt đầu trận mới? Điểm và ván về 0.", isPresented: $confirmNewMatch, titleVisibility: .visible) {
            Button("Trận mới", role: .destructive) { m.score { $0.newMatch() } }
            Button("Huỷ", role: .cancel) {}
        }
    }

    private func teamRow(_ t: Int, _ s: ScoreState) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.team[t]).frame(width: 12, height: 12)
            Text(s.names[t])
                .font(.system(size: 15, weight: s.serving == t ? .bold : .regular))
                .foregroundColor(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if s.games[t] > 0 { Text("(\(s.games[t]))").font(.system(size: 13)).foregroundColor(Theme.muted) }
            Spacer(minLength: 2)
            Button("−") { m.score { $0.adjust(t, -1) } }
                .font(.system(size: 18, weight: .bold))
                .buttonStyle(BoxButton(fill: Theme.surface2, radius: 10, height: 34, wide: false, pad: 10))
            Text("\(s.scores[t])")
                .font(.system(size: 26, weight: .heavy).monospacedDigit())
                .foregroundColor(Theme.text)
                .frame(minWidth: 34)
            Button("+1") { m.score { $0.rallyWon(t) } }
                .font(.system(size: 16, weight: .heavy))
                .buttonStyle(BoxButton(fill: Theme.team[t].opacity(0.3), stroke: Theme.team[t], radius: 10, height: 34, wide: false, pad: 10))
        }
    }

    private func serveRow(_ s: ScoreState) -> some View {
        HStack(spacing: 6) {
            Text("Giao").font(.system(size: 14)).foregroundColor(Theme.muted)
            ForEach([1, 2], id: \.self) { n in
                Button("\(n)") { m.score { $0.setServe($0.serving, n) } }
                    .font(.system(size: 15, weight: .bold))
                    .buttonStyle(BoxButton.segment(s.server == n, height: 32))
            }
            Button("⇄") { m.score { $0.setServe(1 - $0.serving, 2) } }
                .font(.system(size: 16, weight: .bold))
                .buttonStyle(BoxButton(fill: Theme.surface2, radius: 16, height: 32))
            Text(s.call)
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundColor(Theme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func foot(_ t: String, enabled: Bool = true, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 10, height: 36, pad: 2))
            .disabled(!enabled)
    }
}

/// Sân nhỏ: 2 nửa sân theo bên đứng, bếp, người giao. Chạm vào nửa sân = đội đó thắng pha bóng.
struct CourtView: View {
    @EnvironmentObject var m: PadModel

    var body: some View {
        let s = m.settings.score
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Canvas { ctx, size in draw(ctx, size, s) }
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { m.score { $0.rallyWon($0.team(onLeft: true)) } }
                    Color.clear.contentShape(Rectangle()).onTapGesture { m.score { $0.rallyWon($0.team(onLeft: false)) } }
                }
                HStack(spacing: 0) {
                    side(s.team(onLeft: true), s).frame(width: w / 2)
                    side(s.team(onLeft: false), s).frame(width: w / 2)
                }
                .allowsHitTesting(false)
            }
            .frame(width: w, height: h)
        }
    }

    private func side(_ t: Int, _ s: ScoreState) -> some View {
        VStack(spacing: 2) {
            Text("\(s.scores[t])").font(.system(size: 34, weight: .heavy).monospacedDigit()).foregroundColor(.white)
            Text(s.names[t]).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 6)
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ s: ScoreState) {
        let w = size.width, h = size.height
        let r = CGRect(x: 1, y: 1, width: w - 2, height: h - 2)
        let left = s.team(onLeft: true), right = 1 - left
        ctx.fill(Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height), cornerRadius: 8),
                 with: .color(Theme.team[left].opacity(0.55)))
        ctx.fill(Path(roundedRect: CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height), cornerRadius: 8),
                 with: .color(Theme.team[right].opacity(0.55)))
        // Bếp (7 feet mỗi bên lưới trên sân 44 feet)
        let k = r.width * 7 / 44
        ctx.fill(Path(CGRect(x: r.midX - k, y: r.minY, width: 2 * k, height: r.height)), with: .color(.white.opacity(0.10)))
        var lines = Path()
        lines.addRoundedRect(in: r, cornerSize: CGSize(width: 8, height: 8))
        lines.move(to: CGPoint(x: r.midX - k, y: r.minY)); lines.addLine(to: CGPoint(x: r.midX - k, y: r.maxY))
        lines.move(to: CGPoint(x: r.midX + k, y: r.minY)); lines.addLine(to: CGPoint(x: r.midX + k, y: r.maxY))
        lines.move(to: CGPoint(x: r.minX, y: r.midY)); lines.addLine(to: CGPoint(x: r.midX - k, y: r.midY))
        lines.move(to: CGPoint(x: r.midX + k, y: r.midY)); lines.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        ctx.stroke(lines, with: .color(.white.opacity(0.7)), lineWidth: 1.5)
        var net = Path()
        net.move(to: CGPoint(x: r.midX, y: r.minY - 1)); net.addLine(to: CGPoint(x: r.midX, y: r.maxY + 1))
        ctx.stroke(net, with: .color(.white), lineWidth: 3)
        // Bóng ở ô người giao: bên trái nhìn về lưới thì "bên phải" là nửa dưới, bên phải sân thì là nửa trên
        guard s.gameWinner == nil else { return }
        let servLeft = s.serving == left
        let top = servLeft ? !s.serverOnRight : s.serverOnRight
        let x = servLeft ? r.minX + 14 : r.maxX - 14
        let y = top ? r.minY + r.height / 4 : r.maxY - r.height / 4
        ctx.fill(Path(ellipseIn: CGRect(x: x - 7, y: y - 7, width: 14, height: 14)), with: .color(Color(hex: 0xE6F542)))
    }
}

// MARK: - Thêm camera (giống Tab)

struct AddCameraSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var ip = ""
    @State private var name = ""
    @State private var main = false
    @State private var varOnly = false
    @State private var err: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    label("Loại camera")
                    HStack(spacing: 8) {
                        kind("iPhone", "iphone", on: true)
                        kind("Camera IP", "video.fill", on: false)
                        kind("Webcam", "web.camera", on: false)
                    }
                    Text("Bản iPad chỉ nhận iPhone chạy app VAR Cam.").font(.system(size: 13)).foregroundColor(Theme.muted)

                    HStack {
                        label("iPhone đang mở app VarCam trong mạng")
                        Spacer()
                        Button { m.searchNow() } label: {
                            HStack(spacing: 4) {
                                if m.searching { ProgressView().scaleEffect(0.8) } else { Image(systemName: "magnifyingglass") }
                                Text("Tìm lại")
                            }
                            .font(.system(size: 15, weight: .semibold))
                        }
                        .buttonStyle(BoxButton(fill: Theme.surface2, radius: 16, height: 34, wide: false, pad: 12))
                    }
                    if m.blocked {
                        Text("iPad chưa cho VarCheck dùng Mạng cục bộ: vào Cài đặt › Quyền riêng tư & Bảo mật › Mạng cục bộ › bật VarCheck.")
                            .font(.system(size: 14)).foregroundColor(Theme.warn)
                    }
                    if m.nearby.isEmpty {
                        Text(m.searching ? "Đang tìm…" : "Chưa thấy iPhone nào. Mở VAR Cam trên iPhone (cùng mạng Wi-Fi) rồi bấm Tìm lại, hoặc nhập IP bên dưới.")
                            .font(.system(size: 14)).foregroundColor(Theme.muted)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(m.nearby) { p in
                                Button {
                                    ip = p.address
                                    if name.isEmpty || m.nearby.contains(where: { $0.name == name }) { name = p.name }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "iphone")
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(p.name.isEmpty ? "iPhone" : p.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                                            Text(p.address).font(.system(size: 12)).opacity(0.8)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 6)
                                }
                                .buttonStyle(BoxButton.segment(ip == p.address, height: 52))
                            }
                        }
                    }

                    label("Hoặc nhập IP")
                    TextField("192.168.1.92", text: $ip)
                        .keyboardType(.decimalPad)
                        .modifier(BoxField())
                    label("Tên")
                    TextField("Góc chéo trái", text: $name).modifier(BoxField())
                    Toggle(isOn: $main) { Text("★ Camera chính (đứng đầu, lên sóng trước)").foregroundColor(Theme.text) }
                        .tint(Theme.accent)
                    HStack(spacing: 8) {
                        Button("Lên sóng + Check VAR") { varOnly = false }
                            .font(.system(size: 15, weight: .semibold))
                            .buttonStyle(BoxButton.segment(!varOnly, height: 40))
                        Button("Chỉ Check VAR") { varOnly = true }
                            .font(.system(size: 15, weight: .semibold))
                            .buttonStyle(BoxButton.segment(varOnly, height: 40))
                    }
                    if let e = err { Text(e).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.varRed) }
                }
                .padding(20)
            }
            .background(Theme.surface.ignoresSafeArea())
            .navigationTitle("THÊM CAMERA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Thêm") {
                        err = m.addCamera(name: name, address: ip, varOnly: varOnly, main: main)
                        if err == nil { dismiss() }
                    }
                    .disabled(ip.isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            m.searchNow()
            if m.nearby.count == 1, let p = m.nearby.first { ip = p.address; name = p.name }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.muted)
    }

    private func kind(_ t: String, _ icon: String, on: Bool) -> some View {
        HStack(spacing: 5) { Image(systemName: icon); Text(t) }
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(on ? Theme.accent : Theme.muted.opacity(0.6))
            .frame(maxWidth: .infinity, minHeight: 40)
            .card(on ? Theme.accentDark : .clear, radius: 20, stroke: on ? Theme.accent : Theme.stroke)
    }
}

// MARK: - Live

struct LiveSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section("Phát lên") {
                    Picker("Nơi phát", selection: Binding(get: { m.settings.destination }, set: { m.pickDestination($0) })) {
                        ForEach(Destination.allCases) { d in Text(d.title).tag(d) }
                    }
                    .pickerStyle(.segmented)
                    if m.settings.destination == .custom {
                        TextField("rtmp://máy-chủ/live", text: $m.settings.customServer)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    SecureField("Khoá live (stream key)", text: $m.streamKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Khoá live chỉ lưu trong Keychain của iPad. Lấy ở YouTube Studio › Phát trực tiếp, hoặc Facebook › Video trực tiếp.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                Section("Chất lượng (1080p 60 khung/giây)") {
                    Picker("Bitrate", selection: Binding(get: { m.settings.mbps }, set: { m.setBitrate($0) })) {
                        ForEach([6, 8, 10, 12], id: \.self) { b in Text("\(b) Mbps").tag(b) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(m.isLive)
                }
                Section {
                    if m.isLive {
                        Button("■ Dừng live", role: .destructive) { m.stopLive() }
                    } else {
                        Button("● Bắt đầu live lên \(m.settings.destination.short)") {
                            m.goLive()
                            if m.isLive { dismiss() }
                        }
                        .font(.headline)
                        .foregroundColor(Theme.liveRed)
                    }
                    if let l = m.live {
                        Text("\(l.state) · \(l.sentFps) khung/giây · \(String(format: "%.1f", l.mbps)) Mbps · nối lại \(l.reconnects) lần")
                            .font(.footnote.monospacedDigit())
                    }
                }
            }
            .navigationTitle("Live tổng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Cài đặt

struct SettingsSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section("Bảng điểm trên live") {
                    Toggle("Hiện bảng điểm", isOn: Binding(get: { m.settings.showScore }, set: { m.settings.showScore = $0; m.refreshScore() }))
                    Toggle("Hiện đồng hồ", isOn: Binding(get: { m.settings.showClock }, set: { m.settings.showClock = $0; m.refreshScore() }))
                    TextField("Tên giải (dòng trên bảng điểm)", text: Binding(get: { m.settings.title }, set: { m.settings.title = $0; m.refreshScore() }))
                    TextField("Đội 1", text: Binding(get: { m.settings.score.names[0] }, set: { v in m.score { $0.names[0] = v } }))
                    TextField("Đội 2", text: Binding(get: { m.settings.score.names[1] }, set: { v in m.score { $0.names[1] = v } }))
                }
                Section("Luật") {
                    Picker("Chơi tới", selection: Binding(get: { m.settings.score.target }, set: { v in m.score { $0.target = v } })) {
                        ForEach([11, 15, 21], id: \.self) { Text("\($0) điểm").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Số ván", selection: Binding(get: { m.settings.score.bestOf }, set: { v in m.score { $0.bestOf = v } })) {
                        ForEach([1, 3, 5], id: \.self) { Text("\($0) ván").tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Nhật ký") {
                    Text("Ở app Tệp › Trên iPad › VarCheck › Nhat-ky. Gửi file này khi cần xem lỗi.")
                        .font(.footnote)
                    Text("PROGRAM \(m.program.programFps) khung/giây · trễ \(m.program.delayMs) ms · bỏ nhịp \(m.program.droppedTicks)")
                        .font(.footnote.monospacedDigit())
                }
                Section { Text("VarCheck iPad \(APP_VERSION)").foregroundColor(.secondary) }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Chỉnh 1 camera

struct CameraSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    let i: Int
    @State private var pin = ""
    @State private var confirmRemove = false

    var body: some View {
        let st = m.camStats[i]
        NavigationView {
            Form {
                Section(m.camName(i)) {
                    LabeledContent("Địa chỉ", value: m.settings.cams[i].address)
                    LabeledContent("Tình trạng", value: st.live ? "\(st.width)×\(st.height) · \(st.fps) khung/giây · \(String(format: "%.1f", st.mbps)) Mbps" : st.state)
                    if let l = st.latencyMs { LabeledContent("Độ trễ", value: "\(l) ms") }
                    LabeledContent("Đã ghi cho VAR", value: mmss(st.bufferedS))
                    Toggle("Chỉ Check VAR (không lên sóng)", isOn: Binding(get: { m.settings.cams[i].varOnly }, set: { m.setVarOnly(i, $0) }))
                    Button("Dò lại iPhone này") { m.retry(i) }
                }
                Section("Mã PIN của VAR Cam (nếu iPhone có đặt)") {
                    SecureField("PIN", text: $pin).keyboardType(.numberPad)
                    Button("Lưu mã") { m.setPin(i, pin) }
                }
                Section {
                    Button("Bỏ camera", role: .destructive) { confirmRemove = true }
                }
            }
            .navigationTitle("Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
            .confirmationDialog("Bỏ \(m.camName(i)) khỏi danh sách camera?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Bỏ camera", role: .destructive) { m.removeCamera(i); dismiss() }
                Button("Huỷ", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { pin = m.settings.cams[i].pin }
    }
}
