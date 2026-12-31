import SwiftUI
import UniformTypeIdentifiers
import VarCheckCore

/// Ô người chơi đang chọn (đội, chỗ trong "A / B").
struct SlotRef: Identifiable, Equatable {
    let team: Int
    let index: Int
    var id: Int { team * 2 + index }
}

// MARK: - Khung bấm điểm gọn (như Tab)

struct ScoreBox: View {
    @EnvironmentObject var m: PadModel
    @State private var confirmNewMatch = false
    @State private var slot: SlotRef?

    var body: some View {
        let s = m.settings.score
        let L = s.team(onLeft: true), R = 1 - L
        VStack(spacing: 8) {
            CourtView(onSlot: { slot = $0 })
                .aspectRatio(44 / 20, contentMode: .fit)
            HStack(spacing: 8) {
                plusOne(L)
                plusOne(R)
            }
            HStack(alignment: .top, spacing: 8) {
                half(L, s)
                half(R, s)
            }
            HStack(spacing: 6) {
                foot("↶ Hoàn tác", enabled: m.canUndo) { m.undoScore() }
                foot("Ván mới", enabled: s.gameWinner != nil) { m.score { $0.newGame() } }
                foot("Trận mới") { confirmNewMatch = true }
                foot("Đổi sân") { m.score { $0.team0OnLeft.toggle() } }
            }
        }
        .padding(8)
        .card(Theme.surface, radius: 14)
        .alert("Bắt đầu trận mới?", isPresented: $confirmNewMatch) {
            Button("Huỷ", role: .cancel) {}
            Button("Trận mới") { m.score { $0.newMatch() } }
        } message: {
            Text("Tỉ số và số ván về 0 – 0 – 2, giữ nguyên người chơi 2 đội.")
        }
        .sheet(item: $slot) { sl in PlayerPicker(start: sl).environmentObject(m) }
    }

    private func plusOne(_ t: Int) -> some View {
        Button("+1") { rally(t) }
            .font(.system(size: 18, weight: .heavy))
            .buttonStyle(BoxButton(fill: Theme.team[t].opacity(0.35), stroke: Theme.team[t], text: .white, radius: 12, height: 46))
    }

    private func rally(_ t: Int) {
        if m.settings.score.gameWinner != nil { m.say("Ván đã xong — bấm Ván mới"); return }
        m.score { $0.rallyWon(t) }
    }

    private func half(_ t: Int, _ s: ScoreState) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                small("−") { m.score { $0.adjust(t, -1) } }
                Text("\(s.scores[t])").font(.system(size: 22, weight: .heavy).monospacedDigit()).foregroundColor(Theme.text).frame(minWidth: 28)
                small("+") { m.score { $0.adjust(t, 1) } }
            }
            HStack(spacing: 4) {
                ForEach([1, 2], id: \.self) { n in
                    let on = s.serving == t && s.server == n
                    Button("\(n)") { m.score { $0.setServe(t, n) } }
                        .font(.system(size: 15, weight: .bold))
                        .buttonStyle(BoxButton(fill: on ? Theme.accent : Theme.surface2, stroke: on ? Theme.accent : Theme.stroke,
                                               text: on ? Theme.onAccent : Theme.text, radius: 10, height: 32, pad: 2))
                }
                small("⇄") {
                    if m.settings.score.players(t) == nil { m.say("Đội chưa có đủ 2 tên để đổi ô") } else { m.score { $0.swapPlayers(t) } }
                }
            }
        }
    }

    private func small(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a)
            .font(.system(size: 17, weight: .bold))
            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 10, height: 32, pad: 2))
    }

    private func foot(_ t: String, enabled: Bool = true, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 10, height: 36, pad: 2))
            .disabled(!enabled)
    }
}

/// Sân 44:20 như Tab: 2 nửa màu đội, điểm lớn trong bếp, tên trong ô giao. Chạm bếp = đội đó thắng pha; chạm ô = chọn người.
struct CourtView: View {
    @EnvironmentObject var m: PadModel
    var onSlot: (SlotRef) -> Void

    var body: some View {
        let s = m.settings.score
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, k = w * 7 / 44
            let boxW = w / 2 - k
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(ctx, size, s) }
                ForEach([true, false], id: \.self) { left in
                    let t = s.team(onLeft: left)
                    // Bếp: điểm + chạm = thắng pha
                    Text("\(s.scores[t])")
                        .font(.system(size: min(40, h * 0.42), weight: .heavy).monospacedDigit())
                        .foregroundColor(.white)
                        .frame(width: k, height: h)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if s.gameWinner != nil { m.say("Ván đã xong — bấm Ván mới") } else { m.score { $0.rallyWon(t) } }
                        }
                        .offset(x: left ? w / 2 - k : w / 2)
                    // Ô giao: tên người, chạm = chọn người chơi
                    ForEach([1, 2], id: \.self) { box in
                        let top = left ? box == 2 : box == 1
                        let idx = s.playerIndex(t, box: box)
                        Text(name(s, t, idx))
                            .font(.system(size: min(13, h * 0.12), weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .multilineTextAlignment(.center)
                            .padding(2)
                            .frame(width: boxW, height: h / 2)
                            .contentShape(Rectangle())
                            .onTapGesture { onSlot(SlotRef(team: t, index: idx)) }
                            .offset(x: left ? 0 : w / 2 + k, y: top ? 0 : h / 2)
                    }
                }
            }
        }
    }

    private func name(_ s: ScoreState, _ t: Int, _ i: Int) -> String {
        guard let p = s.players(t) else { return i == 0 ? s.names[t] : "＋ chọn" }
        return p[i] == ScoreState.empty ? "＋ chọn" : p[i]
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ s: ScoreState) {
        let w = size.width, h = size.height
        let r = CGRect(x: 1, y: 1, width: w - 2, height: h - 2)
        let left = s.team(onLeft: true), right = 1 - left
        ctx.fill(Path(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height)), with: .color(Theme.team[left].opacity(0.55)))
        ctx.fill(Path(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height)), with: .color(Theme.team[right].opacity(0.55)))
        let k = r.width * 7 / 44
        // Ô người đang giao sáng lên
        if s.gameWinner == nil {
            let servLeft = s.serving == left
            let top = servLeft ? !s.serverOnRight : s.serverOnRight
            let x = servLeft ? r.minX : r.midX + k
            ctx.fill(Path(CGRect(x: x, y: top ? r.minY : r.midY, width: r.width / 2 - k, height: r.height / 2)), with: .color(.white.opacity(0.22)))
        }
        ctx.fill(Path(CGRect(x: r.midX - k, y: r.minY, width: 2 * k, height: r.height)), with: .color(.black.opacity(0.18)))
        var lines = Path()
        lines.addRect(r)
        lines.move(to: CGPoint(x: r.midX - k, y: r.minY)); lines.addLine(to: CGPoint(x: r.midX - k, y: r.maxY))
        lines.move(to: CGPoint(x: r.midX + k, y: r.minY)); lines.addLine(to: CGPoint(x: r.midX + k, y: r.maxY))
        lines.move(to: CGPoint(x: r.minX, y: r.midY)); lines.addLine(to: CGPoint(x: r.midX - k, y: r.midY))
        lines.move(to: CGPoint(x: r.midX + k, y: r.midY)); lines.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        ctx.stroke(lines, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
        var net = Path()
        net.move(to: CGPoint(x: r.midX, y: r.minY - 1)); net.addLine(to: CGPoint(x: r.midX, y: r.maxY + 1))
        ctx.stroke(net, with: .color(.white), lineWidth: 3)
    }
}

// MARK: - Chọn người chơi vào ô sân (như Tab)

struct PlayerPicker: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State var start: SlotRef
    @State private var query = ""
    @State private var askNew = false
    @State private var newName = ""
    @State private var toDelete: String?
    private let teal = Color(hex: 0x0E8C7E)
    private let orange = Color(hex: 0xD9822B)

    var body: some View {
        let s = m.settings.score
        VStack(spacing: 0) {
            HStack {
                Text("Đội \(start.team + 1) · Ô \(start.index + 1)").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                Spacer()
                Button("Xong") { dismiss() }.font(.system(size: 18, weight: .bold)).foregroundColor(.white)
            }
            .padding(16)
            .background(teal)
            VStack(spacing: 12) {
                HStack(spacing: 6) {
                    chip(0, 0, s); chip(0, 1, s)
                    Text("vs").font(.system(size: 15, weight: .bold)).foregroundColor(.gray)
                    chip(1, 0, s); chip(1, 1, s)
                }
                TextField("🔍  Gõ vài chữ để tìm nhanh…  (giữ lâu 1 tên để xoá)", text: $query)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.94)))
                    .foregroundColor(.black)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(list, id: \.self) { n in card(n, s) }
                    }
                }
                HStack(spacing: 8) {
                    Button(query.trimmingCharacters(in: .whitespaces).isEmpty ? "＋ Thêm tên mới" : "＋ Thêm \"\(query.uppercased())\"") {
                        let q = query.trimmingCharacters(in: .whitespaces)
                        if q.isEmpty { newName = ""; askNew = true } else { m.addPlayer(q); put(q.uppercased()); query = "" }
                    }
                    .buttonStyle(BoxButton(fill: teal, stroke: teal, text: .white, radius: 12, height: 46))
                    Button("— Để trống ô này") { put(ScoreState.empty) }
                        .buttonStyle(BoxButton(fill: Color(white: 0.92), stroke: Color(white: 0.85), text: .black, radius: 12, height: 46))
                }
                .font(.system(size: 16, weight: .semibold))
            }
            .padding(16)
        }
        .background(Color.white.ignoresSafeArea())
        .preferredColorScheme(.light)
        .alert("Thêm người chơi", isPresented: $askNew) {
            TextField("Tên người chơi", text: $newName)
            Button("Lưu") { let n = newName.trimmingCharacters(in: .whitespaces); if !n.isEmpty { m.addPlayer(n); put(n.uppercased()) } }
            Button("Huỷ", role: .cancel) {}
        }
        .alert("Xoá \(toDelete ?? "") khỏi danh sách?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Xoá", role: .destructive) { if let n = toDelete { m.removePlayer(n) } }
            Button("Huỷ", role: .cancel) {}
        }
    }

    /// Danh sách đã lọc: người đang ở sân lên trước, tìm không phân biệt dấu.
    private var list: [String] {
        let q = fold(query)
        let onCourt = Set((0...1).flatMap { m.settings.score.players($0) ?? [] })
        return m.settings.players
            .filter { q.isEmpty || fold($0).contains(q) }
            .sorted { (onCourt.contains($0) ? 0 : 1, $0) < (onCourt.contains($1) ? 0 : 1, $1) }
    }

    private func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi")).replacingOccurrences(of: "đ", with: "d")
    }

    private func slotName(_ s: ScoreState, _ t: Int, _ i: Int) -> String? {
        guard let p = s.players(t), p[i] != ScoreState.empty else { return nil }
        return p[i]
    }

    private func chip(_ t: Int, _ i: Int, _ s: ScoreState) -> some View {
        let on = start == SlotRef(team: t, index: i)
        let c = t == 0 ? teal : orange
        return Button { start = SlotRef(team: t, index: i) } label: {
            Text(slotName(s, t, i) ?? "+ Ô \(i + 1)").font(.system(size: 14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .buttonStyle(BoxButton(fill: on ? c : c.opacity(0.12), stroke: c, text: on ? .white : c, radius: 18, height: 38, pad: 6))
    }

    private func card(_ n: String, _ s: ScoreState) -> some View {
        let team: Int? = (0...1).first { (s.players($0) ?? []).contains(n) }
        return VStack(spacing: 4) {
            ZStack {
                Circle().fill(team == 1 ? orange : teal).frame(width: 44, height: 44)
                Text(String(n.prefix(1))).font(.system(size: 20, weight: .bold)).foregroundColor(.white)
            }
            Text(n.capitalized).font(.system(size: 14, weight: .semibold)).foregroundColor(.black).lineLimit(2).multilineTextAlignment(.center)
            if let t = team { Text("Đội \(t + 1)").font(.system(size: 11, weight: .bold)).foregroundColor(t == 0 ? teal : orange) }
        }
        .frame(maxWidth: .infinity, minHeight: 96)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.96)))
        .contentShape(Rectangle())
        .onTapGesture { put(n) }
        .onLongPressGesture { toDelete = n }
    }

    /// Đặt người vào ô đang chọn rồi nhảy sang ô trống kế tiếp.
    private func put(_ n: String) {
        let cur = start
        m.score { $0.place(n, team: cur.team, index: cur.index) }
        let s = m.settings.score
        let order = [SlotRef(team: 0, index: 0), SlotRef(team: 0, index: 1), SlotRef(team: 1, index: 0), SlotRef(team: 1, index: 1)]
        if let next = order.first(where: { $0 != cur && slotName(s, $0.team, $0.index) == nil }) { start = next }
    }
}

// MARK: - Thêm / sửa camera (như Tab)

struct CameraDialog: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    /// nil = thêm mới.
    let index: Int?
    @State private var kind = CamConfig.Kind.iphone
    @State private var ip = ""
    @State private var name = ""
    @State private var password = ""
    @State private var serial = ""
    @State private var rtspURL = ""
    @State private var main = false
    @State private var varOnly = false
    @State private var imou = [ImouDiscovery.Device]()
    @State private var imouSearching = false
    @State private var askDelete = false
    @State private var err: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(index == nil ? "📷  THÊM CAMERA" : "📷  SỬA CAMERA")
                .font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.text)
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    label("Loại camera")
                    HStack(spacing: 8) {
                        kindButton(.iphone, "📱  iPhone\napp VarCam")
                        kindButton(.imou, "📹  Camera IP\nImou · RTSP")
                        Button("🔌  Webcam\ncắm USB") { err = "iPad không nhận webcam cắm USB — dùng iPhone (app VAR Cam) hoặc camera IP." }
                            .font(.system(size: 15, weight: .semibold))
                            .buttonStyle(BoxButton(fill: .clear, stroke: Theme.stroke, text: Theme.muted, radius: 12, height: 56))
                    }
                    if kind == .iphone { iphonePart } else { ipPart }
                    label("Tên")
                    TextField("Tên camera (để trống = tên máy)", text: $name).modifier(BoxField())
                    toggle(main, main ? "★  Camera chính của trận (ô lớn, đứng đầu)" : "☆  Đặt làm camera chính") { main.toggle() }
                    toggle(varOnly, varOnly ? "🔍  Chỉ Check VAR — không lên sóng" : "📡  Lên sóng + Check VAR") { varOnly.toggle() }
                    if varOnly {
                        Text("Camera này chỉ ghi hình để xem lại VAR, không bao giờ lên live. Máy đỡ nặng hơn.")
                            .font(.system(size: 13)).foregroundColor(Theme.muted)
                    }
                    if let e = err { Text(e).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.varRed) }
                }
                .padding(.horizontal, 20)
            }
            HStack(spacing: 8) {
                if index != nil {
                    Button("🗑  Xoá") { askDelete = true }
                        .buttonStyle(BoxButton(fill: Theme.varRed.opacity(0.15), stroke: Theme.varRed, text: Theme.varRed, radius: 12, height: 48, wide: false, pad: 16))
                }
                Spacer()
                Button("Huỷ") { dismiss() }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 48, wide: false, pad: 22))
                Button(index == nil ? "Thêm" : "Lưu", action: save)
                    .font(.system(size: 17, weight: .bold))
                    .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 12, height: 48, wide: false, pad: 26))
            }
            .font(.system(size: 16, weight: .semibold))
            .padding(20)
        }
        .background(Theme.surface.ignoresSafeArea())
        .alert("Xoá \(index.map { m.camName($0) } ?? "")?", isPresented: $askDelete) {
            Button("Xoá", role: .destructive) { if let i = index { m.removeCamera(i) }; dismiss() }
            Button("Huỷ", role: .cancel) {}
        }
        .onAppear(perform: load)
    }

    private var iphonePart: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                label("iPhone đang mở app VarCam trong mạng")
                Spacer()
                Button(m.searching ? "Đang tìm…" : "🔍  Tìm lại") { m.searchNow() }
                    .font(.system(size: 15, weight: .semibold))
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 36, wide: false, pad: 12))
            }
            if m.blocked {
                Text("iPad chưa cho VarCheck dùng Mạng cục bộ: vào Cài đặt › Quyền riêng tư & Bảo mật › Mạng cục bộ › bật VarCheck.")
                    .font(.system(size: 14)).foregroundColor(Theme.warn)
            }
            if m.nearby.isEmpty {
                Text("Không thấy iPhone: mở app VarCam, cùng Wi-Fi với iPad, cho phép \"Mạng cục bộ\". Hoặc nhập IP bên dưới.")
                    .font(.system(size: 14)).foregroundColor(Theme.muted)
            } else {
                Text("Chạm 1 máy để chọn").font(.system(size: 13)).foregroundColor(Theme.muted)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(m.nearby) { p in
                        Button {
                            ip = p.address
                            if name.isEmpty || m.nearby.contains(where: { $0.name == name }) { name = p.name }
                        } label: {
                            Text("📱 \(p.name.isEmpty ? "iPhone" : p.name)\n\(p.address)").font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        }
                        .buttonStyle(BoxButton.segment(ip == p.address, height: 54))
                    }
                }
            }
            label("Hoặc nhập IP")
            TextField("IP iPhone (hiện trên app VarCam)", text: $ip).keyboardType(.decimalPad).modifier(BoxField())
        }
    }

    private var ipPart: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                label("Camera trong mạng")
                Spacer()
                Button(imouSearching ? "Đang tìm…" : "🔍  Tìm lại", action: findImou)
                    .font(.system(size: 15, weight: .semibold))
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 36, wide: false, pad: 12))
            }
            if imou.isEmpty {
                Text(imouSearching ? "Đang tìm…" : "Không thấy camera trong mạng. Nhập IP + mật khẩu, hoặc dán URL RTSP.")
                    .font(.system(size: 14)).foregroundColor(Theme.muted)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(imou) { d in
                        Button { ip = d.ip; serial = d.serial } label: {
                            Text("📹 \(d.ip)\n\(d.serial)").font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        }
                        .buttonStyle(BoxButton.segment(serial == d.serial, height: 54))
                    }
                }
            }
            label("IP + mật khẩu (camera Imou: mã an toàn trên tem)")
            TextField("IP camera (vd 192.168.1.20)", text: $ip).keyboardType(.decimalPad).modifier(BoxField())
            SecureField("Mật khẩu / mã an toàn (in trên tem camera)", text: $password).modifier(BoxField())
            if !serial.isEmpty {
                Text("Serial: \(serial) — đổi IP sau này vẫn tự tìm lại được").font(.system(size: 13)).foregroundColor(Theme.muted)
            }
            label("Camera hãng khác")
            TextField("hoặc URL RTSP đầy đủ: rtsp://…", text: $rtspURL)
                .textInputAutocapitalization(.never).autocorrectionDisabled().modifier(BoxField())
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.muted)
    }

    private func kindButton(_ k: CamConfig.Kind, _ t: String) -> some View {
        let on = kind == k || (k == .imou && kind == .rtsp)
        return Button(t) {
            kind = k
            err = nil
            if k == .imou && imou.isEmpty { findImou() }
        }
        .font(.system(size: 15, weight: .semibold))
        .buttonStyle(BoxButton.segment(on, height: 56))
    }

    private func toggle(_ on: Bool, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a)
            .font(.system(size: 15, weight: .semibold))
            .buttonStyle(BoxButton(fill: on ? Theme.accentDark : Theme.surface2, stroke: on ? Theme.accent : Theme.stroke,
                                   text: on ? Theme.accent : Theme.text, radius: 12, height: 48))
    }

    private func findImou() {
        imouSearching = true
        ImouDiscovery.search(hint: ip) { found in
            DispatchQueue.main.async {
                imou = found
                imouSearching = false
                if found.count == 1, ip.isEmpty, let d = found.first { ip = d.ip; serial = d.serial }
            }
        }
    }

    private func load() {
        guard let i = index else {
            m.searchNow()
            if m.nearby.count == 1, let p = m.nearby.first { ip = p.address; name = p.name }
            return
        }
        let c = m.settings.cams[i]
        kind = c.kind
        ip = c.address
        name = c.title.isEmpty ? c.name : c.title
        serial = c.serial
        varOnly = c.varOnly
        main = i == m.setCams.first
        if c.kind == .rtsp { rtspURL = "rtsp://\(c.address)\(c.rtspPath)" }
        if c.kind != .iphone { password = CamSecret.load(c.secretID) }
    }

    private func save() {
        var c = index.map { m.settings.cams[$0] } ?? CamConfig()
        let n = name.trimmingCharacters(in: .whitespaces)
        var secret: String?
        if kind == .iphone {
            c.kind = .iphone
            c.address = ip
            if index == nil { c.name = n } else { c.title = n }
        } else if !rtspURL.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let u = URLComponents(string: rtspURL.trimmingCharacters(in: .whitespaces)), u.scheme == "rtsp", let h = u.host else {
                err = "URL RTSP chưa đúng (vd rtsp://192.168.1.20/stream1)"
                return
            }
            c.kind = .rtsp
            c.address = h
            c.path = u.path + (u.query.map { "?" + $0 } ?? "")
            c.user = u.user ?? "admin"
            c.serial = ""
            secret = u.password ?? password
            c.title = n
            c.name = n.isEmpty ? "Camera \(h)" : n
        } else {
            c.kind = .imou
            c.address = ip
            c.serial = serial
            c.user = "admin"
            secret = password
            c.title = n
            c.name = n.isEmpty ? "Camera \(ip)" : n
        }
        c.varOnly = varOnly
        err = m.saveCamera(index, c, secret: secret, main: main)
        if err == nil { dismiss() }
    }
}

// MARK: - Live tổng (như Tab)

struct LiveSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("●  LIVE TỔNG").font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.liveRed)
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if m.isLive {
                        Text("⚠ Đang live — thay đổi áp dụng ở lần bấm LIVE sau, không đổi được nơi live.")
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.warn)
                    }
                    label("Live lên")
                    HStack(spacing: 8) {
                        dest(.facebook, "🏆  Thi đấu\nFacebook")
                        dest(.youtube, "🏸  Tập luyện\nYouTube")
                        dest(.custom, "📡  RTMP\ntuỳ chỉnh")
                    }
                    .disabled(m.isLive)
                    switch m.settings.destination {
                    case .facebook:
                        label("Fanpage Facebook")
                        Text("Bản iPad chưa đăng nhập Facebook được: mở Facebook › Video trực tiếp › Phần mềm phát trực tiếp, chép Khoá luồng rồi dán vào đây.")
                            .font(.system(size: 13)).foregroundColor(Theme.muted)
                    case .youtube:
                        label("Kênh YouTube")
                        Text("Bản iPad chưa đăng nhập YouTube được: mở YouTube Studio › Phát trực tiếp, chép Khoá sự kiện trực tiếp rồi dán vào đây.")
                            .font(.system(size: 13)).foregroundColor(Theme.muted)
                    case .custom:
                        label("Máy chủ RTMP")
                        TextField("rtmp:// hoặc rtmps:// máy chủ", text: $m.settings.customServer)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().modifier(BoxField())
                    }
                    SecureField(m.settings.destination == .custom ? "Stream key (để trống nếu URL đã đầy đủ)" : "Khoá live (stream key)", text: $m.streamKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().modifier(BoxField())
                    label("Chất lượng: 1080p · 60 khung/giây (cố định)")
                    HStack(spacing: 8) {
                        ForEach([6, 8, 10, 12], id: \.self) { b in
                            Button("\(b) Mbps") { m.setBitrate(b) }
                                .font(.system(size: 15, weight: .semibold))
                                .buttonStyle(BoxButton.segment(m.settings.mbps == b, height: 44))
                        }
                    }
                    .disabled(m.isLive)
                    Text("Mạng tải lên của sân phải lớn hơn mức chọn. Facebook nên 6–8, YouTube nên 8–12.")
                        .font(.system(size: 13)).foregroundColor(Theme.muted)
                    if let l = m.live {
                        Text("\(l.state) · \(l.sentFps) khung/giây · \(String(format: "%.1f", l.mbps)) Mbps · nối lại \(l.reconnects) lần · \(mmss(l.seconds))")
                            .font(.system(size: 13).monospacedDigit()).foregroundColor(Theme.text)
                    }
                }
                .padding(.horizontal, 20)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Huỷ") { dismiss() }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 48, wide: false, pad: 22))
                Button("Lưu") {
                    _ = KeyStore.save(m.settings.destination, m.streamKey.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .font(.system(size: 17, weight: .bold))
                .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 12, height: 48, wide: false, pad: 26))
            }
            .font(.system(size: 16, weight: .semibold))
            .padding(20)
        }
        .background(Theme.surface.ignoresSafeArea())
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.muted)
    }

    private func dest(_ d: Destination, _ t: String) -> some View {
        Button(t) { m.pickDestination(d) }
            .font(.system(size: 15, weight: .semibold))
            .buttonStyle(BoxButton.segment(m.settings.destination == d, height: 60))
    }
}

// MARK: - Cài đặt (như Tab)

struct SettingsSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var place = false
    @State private var audio = false
    @State private var pickQuy = false
    @State private var quyResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Cài đặt").font(.system(size: 22, weight: .heavy)).foregroundColor(Theme.text)
                Spacer()
                Button("Xong") { dismiss() }
                    .font(.system(size: 17, weight: .bold))
                    .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 12, height: 42, wide: false, pad: 20))
            }
            .padding(20)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    label("Tên giải đấu")
                    TextField("Tên giải trên bảng điểm", text: Binding(get: { m.settings.title }, set: { m.settings.title = $0; m.refreshScore() }))
                        .modifier(BoxField())
                    label("Bảng điểm trên live")
                    HStack(spacing: 8) {
                        Button(m.settings.showScore ? "📊 Bảng: HIỆN" : "📊 Bảng: ẨN") { m.settings.showScore.toggle(); m.refreshScore() }
                            .buttonStyle(BoxButton.segment(m.settings.showScore, height: 46))
                        Button("📐 Cỡ & vị trí…") { place = true }
                            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 46))
                    }
                    label("Ván tới")
                    HStack(spacing: 8) {
                        ForEach([11, 15, 21], id: \.self) { t in
                            Button("\(t)") { m.score { $0.target = t } }
                                .buttonStyle(BoxButton.segment(m.settings.score.target == t, height: 44))
                        }
                    }
                    label("Ghi hình VAR")
                    HStack(spacing: 8) {
                        ForEach([(0, "Cả hai"), (1, "Chỉ iPad"), (2, "Chỉ iPhone")], id: \.0) { k, t in
                            Button(t) { m.setVarRecord(k) }
                                .buttonStyle(BoxButton.segment(m.settings.varRecord == k, height: 44))
                        }
                    }
                    Text(varRecordNote).font(.system(size: 12)).foregroundColor(Theme.muted)
                    label("Âm thanh & thành viên")
                    HStack(spacing: 8) {
                        Button("🔊 Tiếng: \(m.audioLabel)") { audio = true }
                            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 46))
                        Button("📥 Thành viên từ Quỹ") { pickQuy = true }
                            .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 46))
                    }
                    label("Bấm điểm trên điện thoại (cùng Wi-Fi với iPad)")
                    Text(ScoreRemote.url() ?? "iPad chưa nối Wi-Fi")
                        .font(.system(size: 17, weight: .bold).monospacedDigit())
                        .foregroundColor(Theme.accent)
                        .textSelection(.enabled)
                    Text("VarCheck iPad \(APP_VERSION) · Nhật ký: app Tệp › Trên iPad › VarCheck › Nhat-ky · PROGRAM \(m.program.programFps) khung/giây")
                        .font(.system(size: 12)).foregroundColor(Theme.muted)
                        .padding(.top, 10)
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .background(Theme.surface.ignoresSafeArea())
        .sheet(isPresented: $place) { ScorePlaceSheet().environmentObject(m).presentationDetents([.medium]) }
        .sheet(isPresented: $audio) { AudioSheet().environmentObject(m) }
        .fileImporter(isPresented: $pickQuy, allowedContentTypes: [.json, .plainText, .data]) { r in
            guard case .success(let url) = r else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            quyResult = (try? Data(contentsOf: url)).map { m.importQuy($0) } ?? "Không đọc được file"
        }
        .alert("Nhập thành viên từ Quỹ", isPresented: Binding(get: { quyResult != nil }, set: { if !$0 { quyResult = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(quyResult ?? "") }
    }

    private var varRecordNote: String {
        switch m.settings.varRecord {
        case 1: return "iPad ghi hết, iPhone không ghi (iPhone mát hơn). Wi-Fi chập chờn có thể thiếu khung khi xem VAR."
        case 2: return "iPhone (VAR Cam 1.14+) tự ghi, xem VAR tải hình gốc từ iPhone (chờ lâu hơn); tắt app VAR Cam là mất VAR góc đó. iPad vẫn ghi để dự phòng."
        default: return "Cả hai cùng ghi: xem VAR mở ngay, đoạn đang soi tự thay bằng hình gốc iPhone; iPhone mất kết nối vẫn còn hình iPad."
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.muted).padding(.top, 4)
    }
}

/// 📐 Cỡ & vị trí bảng tỉ số: kéo là thấy ngay trên live.
struct ScorePlaceSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("📐 Cỡ & vị trí bảng tỉ số").font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.text)
            slider("Cỡ", \.scoreScale, 0.5...2.0)
            slider("Trái ↔ Phải", \.scoreX, 0...1)
            slider("Trên ↕ Dưới", \.scoreY, 0...1)
            slider("Chữ tên giải", \.titleScale, 0.6...1.6)
            HStack(spacing: 8) {
                Button("↺ Về mặc định (góc trên trái, cỡ 100%)") {
                    m.settings.scoreScale = 1; m.settings.scoreX = 0.03; m.settings.scoreY = 0.05; m.settings.titleScale = 1
                    m.refreshScore()
                }
                .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 44))
                Button("Xong") { dismiss() }
                    .font(.system(size: 16, weight: .bold))
                    .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 12, height: 44, wide: false, pad: 24))
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface.ignoresSafeArea())
    }

    private func slider(_ t: String, _ k: WritableKeyPath<PadSettings, Double>, _ r: ClosedRange<Double>) -> some View {
        HStack {
            Text(t).foregroundColor(Theme.text).frame(width: 120, alignment: .leading)
            Slider(value: Binding(get: { m.settings[keyPath: k] }, set: { m.settings[keyPath: k] = $0; m.refreshScore() }), in: r, step: 0.05)
                .tint(Theme.accent)
            Text("\(Int((m.settings[keyPath: k] * 100).rounded()))%").font(.system(size: 14).monospacedDigit()).foregroundColor(Theme.muted).frame(width: 50)
        }
    }
}

/// 🔊 Tiếng của live tổng.
struct AudioSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var mix = false
    @State private var cams = Set<Int>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("🔊 Tiếng của live tổng").font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.text)
            radio(!mix, "Micro của camera đang hiện trên PROGRAM (đổi góc là đổi tiếng)") { mix = false }
            radio(mix, "Trộn micro của các camera được tích (tiếng liền, không đổi khi chuyển góc)") { mix = true }
            if mix {
                ForEach(m.setCams, id: \.self) { i in
                    Button {
                        if cams.contains(i) { cams.remove(i) } else { cams.insert(i) }
                    } label: {
                        HStack { Text(cams.contains(i) ? "☑" : "☐").font(.system(size: 20)); Text(m.camName(i)); Spacer() }
                    }
                    .foregroundColor(Theme.text)
                    .padding(.leading, 28)
                }
            }
            Text("Camera nào không gửi tiếng (mic tắt trên iPhone) thì không có trong phần trộn.")
                .font(.system(size: 12)).foregroundColor(Theme.muted)
            Spacer()
            HStack {
                Spacer()
                Button("Huỷ") { dismiss() }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 46, wide: false, pad: 22))
                Button("Xong") {
                    m.settings.audioMix = mix
                    m.settings.mixCams = cams.sorted()
                    m.applyAudio()
                    dismiss()
                }
                .font(.system(size: 16, weight: .bold))
                .buttonStyle(BoxButton(fill: Theme.accent, stroke: Theme.accent, text: Theme.onAccent, radius: 12, height: 46, wide: false, pad: 24))
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(20)
        .background(Theme.surface.ignoresSafeArea())
        .onAppear {
            mix = m.settings.audioMix
            cams = Set(m.settings.mixCams)
        }
    }

    private func radio(_ on: Bool, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            HStack(alignment: .top) { Text(on ? "◉" : "○").font(.system(size: 20)); Text(t).multilineTextAlignment(.leading); Spacer() }
        }
        .foregroundColor(on ? Theme.accent : Theme.text)
    }
}

/// Giữ lâu 🔖: các tình huống đã đánh dấu.
struct MarksSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var askClear = false
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss  dd/MM"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tình huống đã đánh dấu").font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.text)
            if m.savedMarks.isEmpty {
                Text("Chưa có tình huống nào. Bấm 🔖 ĐÁNH DẤU khi có pha cần xem lại (giữ 20 giây của mọi camera).")
                    .foregroundColor(Theme.muted)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(m.savedMarks) { mk in
                        Button("🔖 \(Self.fmt.string(from: mk.at))  ·  \(mk.frozen.count) camera") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { m.openMark(mk) }
                        }
                        .font(.system(size: 17, weight: .semibold).monospacedDigit())
                        .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 52))
                    }
                }
            }
            HStack {
                Button("Xoá hết") { askClear = true }
                    .buttonStyle(BoxButton(fill: Theme.varRed.opacity(0.15), stroke: Theme.varRed, text: Theme.varRed, radius: 12, height: 46, wide: false, pad: 18))
                    .disabled(m.savedMarks.isEmpty)
                Spacer()
                Button("Đóng") { dismiss() }
                    .buttonStyle(BoxButton(fill: Theme.surface2, radius: 12, height: 46, wide: false, pad: 24))
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(20)
        .background(Theme.surface.ignoresSafeArea())
        .alert("Xoá hết \(m.savedMarks.count) tình huống đã lưu?", isPresented: $askClear) {
            Button("Xoá", role: .destructive) { m.clearMarks() }
            Button("Huỷ", role: .cancel) {}
        } message: { Text("Không lấy lại được.") }
    }
}
