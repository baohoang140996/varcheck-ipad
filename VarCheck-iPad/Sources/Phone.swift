import SwiftUI
import VarCheckCore

/// Trạng thái + lệnh của 1 iPhone đang chạy VAR Cam (cổng 8555), như bảng điều khiển trên Tab S6.
@MainActor
final class PhoneControl: ObservableObject {
    @Published private(set) var s = [String: Any]()
    @Published private(set) var problem = "Đang kết nối iPhone…"
    @Published private(set) var needPin = false
    @Published var zoom = 1.0
    let view = VideoView()
    private weak var model: PadModel?
    private let index: Int
    private var timer: Timer?
    private var zoomSend: DispatchWorkItem?
    /// Vừa bấm: bỏ qua trạng thái cũ từ lần hỏi đang chạy dở.
    private var quietUntil = Date.distantPast
    private var gen = 0
    /// Căn vạch (camera vạch): 0 = không · 1 = chờ điểm gần · 2 = chờ điểm xa · 3 = chờ chạm phía trong sân.
    @Published private(set) var calib = 0
    private var calA = CGPoint.zero
    private var calB = CGPoint.zero

    init(_ m: PadModel, _ i: Int) { model = m; index = i }

    func doubles(_ k: String) -> [Double] { (s[k] as? [NSNumber])?.map { $0.doubleValue } ?? (s[k] as? [Double]) ?? [] }
    var hasLine: Bool { doubles("linePts").count == 4 && Int(num("lineIn")) != 0 }

    func startCalib() {
        calib = 1
        view.lineMarks = nil
    }
    func cancelCalib() {
        calib = 0
        showLine()
    }
    func clearLine() {
        calib = 0
        set(["linePts": [Double]()])
        s["lineIn"] = 0
        view.lineMarks = nil
    }
    private func tapCalib(_ p: CGPoint) {
        switch calib {
        case 1:
            calA = p
            calib = 2
        case 2:
            guard hypot(p.x - calA.x, p.y - calA.y) > 0.03 else { return }
            calB = p
            calib = 3
            view.lineMarks = [calA, calB]
        default:
            // Dấu tích chéo (B−A)×(Q−A) của điểm trong sân — iPhone dùng cùng công thức
            let cross = (calB.x - calA.x) * (p.y - calA.y) - (calB.y - calA.y) * (p.x - calA.x)
            guard abs(cross) > 0.0005 else { return }
            calib = 0
            set(["linePts": [Double(calA.x), Double(calA.y), Double(calB.x), Double(calB.y)], "lineIn": cross > 0 ? 1 : -1])
            model?.say("Đã căn vạch cho \(model?.camName(index) ?? "camera") — iPhone bắt đầu dò bóng nảy")
        }
    }
    /// Vẽ vạch iPhone đang dùng lên hình.
    private func showLine() {
        guard calib == 0 else { return }
        let p = doubles("linePts")
        view.lineMarks = p.count == 4 ? [CGPoint(x: p[0], y: p[1]), CGPoint(x: p[2], y: p[3])] : nil
    }

    func open() {
        model?.engine.preview(index, view.sink)
        view.onTap = { [weak self] p, hold in
            guard let self else { return }
            if self.calib > 0 { self.tapCalib(p); return }
            self.act(hold ? "focusLock" : "focus", ["x": Double(p.x), "y": Double(p.y)])
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    func close() {
        timer?.invalidate()
        timer = nil
        model?.engine.preview(nil, nil)
    }

    func has(_ k: String) -> Bool { s[k] != nil }
    func str(_ k: String) -> String { s[k] as? String ?? "" }
    func num(_ k: String) -> Double { (s[k] as? NSNumber)?.doubleValue ?? 0 }
    func flag(_ k: String) -> Bool { (s[k] as? NSNumber)?.boolValue ?? false }
    func ints(_ k: String) -> [Int] { (s[k] as? [NSNumber])?.map { $0.intValue } ?? [] }
    var ready: Bool { !s.isEmpty && problem.isEmpty }

    func refresh() { if Date() > quietUntil { send("GET", "/status", [:]) } }
    func set(_ b: [String: Any]) {
        for (k, v) in b { s[k] = v } // hiện ngay, iPhone trả lời thì chỉnh lại
        quietUntil = Date().addingTimeInterval(1.5)
        send("POST", "/settings", b)
    }
    func act(_ name: String, _ kv: [String: Any]) {
        quietUntil = Date().addingTimeInterval(1)
        send("POST", "/action", kv.merging(["action": name]) { a, _ in a })
    }
    func slide(_ v: Double) {
        zoom = v
        quietUntil = Date().addingTimeInterval(1.5)
        zoomSend?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.act("zoom", ["value": v]) }
        zoomSend = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
    func usePin(_ p: String) {
        model?.setPin(index, p)
        needPin = false
        send("GET", "/status", [:])
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]) {
        guard let m = model else { return }
        let h = m.engine.cameras[index].hostNow.value
        guard !h.isEmpty else { problem = "Chưa biết IP iPhone — chờ ô camera có hình trước"; return }
        gen += 1
        let g = gen
        VarCamHTTP.call(h, method, path, body, pin: m.settings.cams[index].pin, timeout: 4) { [weak self] code, j in
            DispatchQueue.main.async {
                guard let self, self.timer != nil else { return }
                if code == 401 { self.needPin = true; self.problem = "iPhone cần mã 4 số"; return }
                guard code == 200, !j.isEmpty else {
                    self.problem = "Không kết nối được iPhone (\(h)). Kiểm tra VAR Cam đang mở và cùng Wi-Fi."
                    return
                }
                self.problem = ""
                if g == self.gen, j["zoom"] != nil || j["lens"] != nil { // câu trả lời đầy đủ và mới nhất
                    self.s = j
                    self.showLine()
                    if self.zoomSend == nil || Date() > self.quietUntil { self.zoom = max(1, self.num("zoom")) }
                }
            }
        }
    }
}

/// 🎛 Điều khiển iPhone từ xa: hình bên trái (chạm = lấy nét, giữ = khoá), nút chỉnh bên phải.
struct PhonePanel: View {
    @ObservedObject var model: PadModel
    let index: Int
    var onEdit: () -> Void
    var onClose: () -> Void
    @StateObject private var c: PhoneControl
    @State private var pin = ""

    init(model: PadModel, index: Int, onEdit: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self.index = index
        self.onEdit = onEdit
        self.onClose = onClose
        _c = StateObject(wrappedValue: PhoneControl(model, index))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(model.camName(index)).font(.system(size: 18, weight: .bold)).lineLimit(1)
                Text(status).font(.system(size: 12.5).monospacedDigit()).foregroundColor(Theme.muted).lineLimit(1).padding(.leading, 6)
                Spacer(minLength: 8)
                Button("⚙ Sửa / xoá", action: onEdit).buttonStyle(BoxButton(fill: Theme.surface2, height: 36, wide: false, pad: 14))
                Button("Xong", action: onClose).font(.system(size: 14, weight: .bold))
                    .buttonStyle(BoxButton(fill: Theme.accent, stroke: .clear, text: Theme.onAccent, height: 36, wide: false, pad: 22))
            }
            if !warning.isEmpty { Text(warning).font(.system(size: 13)).foregroundColor(Theme.warn).fixedSize(horizontal: false, vertical: true) }
            if c.needPin {
                HStack {
                    TextField("Mã 4 số trên màn hình VAR Cam", text: $pin).modifier(BoxField())
                    Button("Kết nối") { c.usePin(pin) }.buttonStyle(BoxButton(fill: Theme.accent, text: Theme.onAccent, height: 36, wide: false, pad: 16))
                }
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    VideoPane(view: c.view).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .top) {
                            if c.flag("locked") {
                                Text("KHOÁ AE/AF").font(.system(size: 13, weight: .bold)).foregroundColor(Theme.onAccent)
                                    .padding(.horizontal, 10).padding(.vertical, 3).background(Theme.accent, in: RoundedRectangle(cornerRadius: 6)).padding(.top, 10)
                            }
                        }
                        .overlay(alignment: .center) {
                            if c.calib > 0 {
                                Text(c.calib == 1 ? "① Chạm 1 điểm trên vạch, GẦN máy" : c.calib == 2 ? "② Chạm 1 điểm trên vạch, XA máy" : "③ Chạm vào phía TRONG sân")
                                    .font(.system(size: 20, weight: .heavy)).foregroundColor(Theme.onAccent)
                                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            Text(c.calib > 0 ? "Phóng to (2 ngón) để chạm đúng giữa vạch" : "Chạm: lấy nét  ·  Giữ: khoá nét & sáng").font(.system(size: 12)).foregroundColor(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4).background(Theme.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                                .padding(.bottom, 8).allowsHitTesting(false)
                        }
                    left.disabled(!c.ready).opacity(c.ready ? 1 : 0.5)
                }
                .frame(maxWidth: .infinity)
                ScrollView { right }.disabled(!c.ready).opacity(c.ready ? 1 : 0.5).frame(width: 440)
            }
        }
        .font(.system(size: 14, weight: .medium)).foregroundColor(Theme.text)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface.ignoresSafeArea())
        .onAppear { c.open() }
        .onDisappear { c.close() }
    }

    private var status: String {
        guard c.ready else { return "" }
        var p = [String]()
        if c.has("battery"), c.num("battery") >= 0 { p.append("Pin \(Int(c.num("battery") * 100))%\(c.flag("charging") ? " ⚡" : "")") }
        switch c.str("thermal") {
        case "critical": p.append("⚠ QUÁ NÓNG")
        case "serious": p.append("⚠ Máy nóng")
        case "fair": p.append("Máy ấm")
        case "": break
        default: p.append("Máy mát")
        }
        p.append((c.str("activeSize").isEmpty ? "" : c.str("activeSize") + " ") + "\(Int(c.num("fpsNow"))) fps")
        if !c.str("shutter").isEmpty { p.append("\(c.str("shutter"))\(c.num("iso") > 0 ? " · ISO \(Int(c.num("iso")))" : "")") }
        if c.num("evBias") < -0.05 { p.append(String(format: "chống cháy sáng %.1f EV", c.num("evBias"))) }
        p.append(String(format: "%.1f Mbps", c.num("mbpsNow")))
        if c.flag("dimmed") { p.append("màn hình tắt") }
        return p.joined(separator: "  ·  ")
    }
    private var warning: String {
        if !c.problem.isEmpty { return c.problem }
        var p = [String]()
        if c.num("thermalCapFps") > 0 { p.append("tạm hạ \(Int(c.num("thermalCapFps"))) khung/giây vì nóng") }
        if !c.str("cameraError").isEmpty { p.append(c.str("cameraError")) }
        if !c.has("caps") { p.append("iPhone chạy VAR Cam bản cũ, thiếu 4K / 120 khung") }
        return p.joined(separator: " · ")
    }

    private var maxZoom: Double { max(1.1, c.num("maxZoom") > 1 ? c.num("maxZoom") : 6) }
    private func zoomStep(_ d: Double) { c.slide(min(maxZoom, max(1, ((c.zoom * 10).rounded() + d) / 10))) }

    /// Dưới hình: zoom, ống kính, khoá nét / xoay / tắt màn hình.
    private var left: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(format: "Zoom %.1f×", c.zoom)).font(.system(size: 14, weight: .bold).monospacedDigit()).frame(width: 88, alignment: .leading)
                Button("−") { zoomStep(-1) }.font(.system(size: 18)).buttonStyle(BoxButton(fill: Theme.surface2, height: 34, wide: false, pad: 16))
                Slider(value: Binding(get: { min(maxZoom, c.zoom) }, set: { c.slide($0) }), in: 1...maxZoom).tint(Theme.accent)
                Button("+") { zoomStep(1) }.font(.system(size: 18)).buttonStyle(BoxButton(fill: Theme.surface2, height: 34, wide: false, pad: 16))
            }
            let lenses = c.s["lenses"] as? [String] ?? [], names = c.s["lensLabels"] as? [String] ?? []
            if lenses.count > 1 {
                group(lenses.enumerated().map { ($1, names.indices.contains($0) ? names[$0] : $1) }, c.str("lens")) { c.set(["lens": $0]) }
            }
            HStack(spacing: 6) {
                toggle("🔒 Khoá nét & sáng", c.flag("locked")) { c.act("lock", ["value": $0]) }
                toggle("↻ Xoay 180°", c.flag("rotate180")) { c.set(["rotate180": $0]) }
                toggle("🌙 Tắt màn hình iPhone", c.flag("dimmed")) { c.act("dim", ["value": $0]) }
            }
        }
    }

    private var lightHint: String {
        switch c.str("lighting") {
        case "smart": return "Nên dùng: không nháy dưới đèn, tự nhanh lên khi trời sáng."
        case "mains50": return "Luôn 1/100 s, không nháy dưới đèn sân."
        case "outdoor": return "Màn trập nhanh, chỉ dùng dưới nắng."
        case "manual": return "Giữ đúng số này. Dưới đèn sân: 1/100 hoặc 1/50 s để không nháy."
        default: return "iPhone tự chỉnh màn trập và ISO."
        }
    }

    /// Cột phải: ánh sáng, độ phân giải, khung/giây, Mbps, tiếng — thấy hết, không phải kéo.
    private var right: some View {
        VStack(alignment: .leading, spacing: 8) {
            lineSection
            caption("ÁNH SÁNG SÂN")
            group([("smart", "Thông minh"), ("mains50", "Đèn sân"), ("outdoor", "Ngoài trời"), ("auto", "Tự động")]
                + (c.has("shutterSteps") ? [("manual", "Chỉnh tay")] : []), c.str("lighting")) { c.set(["lighting": $0]) }
            note(lightHint)
            if c.str("lighting") == "manual", c.has("shutterSteps") {
                HStack(spacing: 12) {
                    stepper("MÀN TRẬP", "1/\(Int(c.num("manualShutter"))) s", "manualShutter", c.ints("shutterSteps"))
                    stepper("ISO (BƯỚC 5)", "\(Int(c.num("manualISO")))", "manualISO", c.ints("isoSteps"))
                }
            }
            let caps = c.s["caps"] as? [String: Any]
            let ok = (caps?[c.str("resolution")] as? [NSNumber])?.map { $0.intValue } ?? []
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    caption("ĐỘ PHÂN GIẢI")
                    group([("p720", "720p"), ("p1080", "1080p"), ("p2160", "4K")].filter { caps == nil || caps![$0.0] != nil }, c.str("resolution")) { c.set(["resolution": $0]) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    caption("KHUNG/GIÂY")
                    group([30, 60, 120].filter { ok.isEmpty || ok.contains($0) }.map { ("\($0)", "\($0)") }, "\(Int(c.num("fps")))") { c.set(["fps": Int($0)!]) }
                }
            }
            note("Đổi 2 mục này: hình mất 1–2 giây rồi tự lên lại.")
            caption("CHẤT LƯỢNG (MBPS)")
            group(["6", "8", "10", "14", "20", "30"].map { ($0, $0) }, "\(Int(c.num("bitrateMbps")))") { c.set(["bitrateMbps": Int($0)!]) }
            caption("TIẾNG MIC IPHONE")
            group([("off", "Tắt"), ("court", "Toàn sân")] + (c.has("micMode") ? [("voice", "Giọng nói")] : []),
                  !c.flag("audio") ? "off" : c.has("micMode") ? c.str("micMode") : "court") {
                c.set($0 == "off" ? ["audio": false] : ["audio": true, "micMode": $0])
            }
        }
    }

    /// Camera vạch: chỉ ghi hình gốc để check trong/ngoài, gửi iPad hình nhỏ; căn vạch để iPhone dò bóng nảy.
    @ViewBuilder private var lineSection: some View {
        caption("📏 CAMERA VẠCH (CHECK TRONG / NGOÀI)")
        if c.has("lineSupported") {
            group([("off", "Camera thường"), ("on", "Camera vạch")], c.flag("lineMode") ? "on" : "off") { c.set(["lineMode": $0 == "on"]) }
            if c.flag("lineMode") {
                note("iPhone ghi hình gốc theo độ phân giải / khung / Mbps bên dưới, chỉ gửi iPad hình nhỏ 960×540. Nên chọn 1080p 120 (ban ngày) hoặc 1080p 60, 20–30 Mbps. Camera vạch không dùng để lên sóng.")
                let t = c.num("tilt")
                if c.has("tilt"), t < 900 {
                    Text(abs(t) < 0.8 ? "Máy cân ✓" : String(format: "Máy nghiêng %.1f° — chỉnh chân máy cho cân", abs(t)))
                        .font(.system(size: 13, weight: .bold)).foregroundColor(abs(t) < 0.8 ? Color(hex: 0x2ECC71) : Theme.warn)
                }
                HStack(spacing: 6) {
                    if c.calib > 0 {
                        Button("Huỷ căn vạch") { c.cancelCalib() }.buttonStyle(BoxButton.segment(true, height: 34))
                    } else {
                        Button(c.hasLine ? "Căn lại vạch" : "Căn vạch") { c.startCalib() }.buttonStyle(BoxButton.segment(false, height: 34))
                        if c.hasLine { Button("Xoá vạch") { c.clearLine() }.buttonStyle(BoxButton.segment(false, height: 34)) }
                    }
                }
                .font(.system(size: 13, weight: .medium))
                note(c.hasLine ? (c.flag("lineDetect") ? "Đã căn vạch ✓ · iPhone đang dò bóng nảy (thử nghiệm)." : "Đã căn vạch ✓")
                     : "Chưa căn vạch: bấm Căn vạch rồi chạm lên hình bên trái theo hướng dẫn.")
            }
        } else {
            note("Cần VAR Cam 1.15 trở lên trên iPhone này.")
        }
    }

    private func caption(_ t: String) -> some View {
        Text(t).font(.system(size: 11, weight: .bold).monospacedDigit()).kerning(1).foregroundColor(Theme.muted).padding(.top, 4)
    }
    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 12)).foregroundColor(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
    private func group(_ o: [(String, String)], _ cur: String, _ pick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(o, id: \.0) { k, n in Button(n) { pick(k) }.buttonStyle(BoxButton.segment(cur == k, height: 34)) }
        }
        .font(.system(size: 13, weight: .medium))
    }
    private func toggle(_ t: String, _ on: Bool, _ f: @escaping (Bool) -> Void) -> some View {
        Button(t) { f(!on) }.font(.system(size: 13, weight: .medium)).buttonStyle(BoxButton.segment(on, height: 34))
    }
    private func stepper(_ t: String, _ v: String, _ key: String, _ steps: [Int]) -> some View {
        func go(_ d: Int) {
            guard !steps.isEmpty else { return }
            let x = max(1, c.num(key))
            let i = steps.indices.min { abs(log(Double(steps[$0]) / x)) < abs(log(Double(steps[$1]) / x)) } ?? 0
            c.set(["lighting": "manual", key: steps[min(steps.count - 1, max(0, i + d))]])
        }
        return VStack(alignment: .leading, spacing: 8) {
            caption(t)
            HStack(spacing: 4) {
                Button("−") { go(-1) }.font(.system(size: 18)).buttonStyle(BoxButton(fill: Theme.surface2, height: 34, wide: false, pad: 14))
                Text(v).font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundColor(Theme.accent).lineLimit(1).frame(maxWidth: .infinity)
                Button("+") { go(1) }.font(.system(size: 18)).buttonStyle(BoxButton(fill: Theme.surface2, height: 34, wide: false, pad: 14))
            }
        }
    }
}
