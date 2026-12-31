import SwiftUI

/// Bộ màu "phòng VAR" của bản Android (res/values/colors.xml).
enum Theme {
    static let bg = Color(hex: 0x0A0D12)
    static let surface = Color(hex: 0x11161D)
    static let surface2 = Color(hex: 0x18202A)
    static let stroke = Color(hex: 0x253040)
    static let text = Color(hex: 0xE9EEF4)
    static let muted = Color(hex: 0x8C99A9)
    static let accent = Color(hex: 0xF4B740)
    static let accentDark = Color(hex: 0x2E250F)
    static let onAccent = Color(hex: 0x1A1300)
    static let varRed = Color(hex: 0xE5484D)
    static let varRedDark = Color(hex: 0xB8262C)
    static let liveRed = Color(hex: 0xFF3347)
    static let ok = Color(hex: 0x34D399)
    static let warn = Color(hex: 0xF5A524)
    static let tile = Color(hex: 0x05080B)
    static let button = Color(hex: 0x1C232D)
    static let team = [Color(hex: 0x27AE60), Color(hex: 0xD9483B)]
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

extension View {
    /// Nền bo góc + viền mảnh.
    func card(_ fill: Color, radius: CGFloat, stroke: Color = Theme.stroke, width: CGFloat = 1) -> some View {
        background(RoundedRectangle(cornerRadius: radius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(stroke, lineWidth: width).allowsHitTesting(false))
    }
}

/// Mọi nút của app: nền, viền, chữ; nhấn thì sáng lên.
struct BoxButton: ButtonStyle {
    var fill = Color.clear
    var stroke = Theme.stroke
    var text = Theme.text
    var radius: CGFloat = 12
    var height: CGFloat?
    /// Giãn hết bề ngang.
    var wide = true
    var pad: CGFloat = 6
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .foregroundColor(text)
            .multilineTextAlignment(.center)
            .padding(.horizontal, pad)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: height, maxHeight: height)
            .card(fill, radius: radius, stroke: stroke)
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .brightness(c.isPressed ? 0.15 : 0)
            .opacity(enabled ? 1 : 0.4)
    }
}

extension BoxButton {
    /// Nút tua / khung trong VAR.
    static func control(_ h: CGFloat) -> BoxButton { BoxButton(fill: Theme.surface2, radius: 14, height: h, pad: 2) }
    /// Nhóm chọn: ô đang chọn nền vàng sẫm, chữ vàng.
    static func segment(_ on: Bool, height: CGFloat, wide: Bool = true) -> BoxButton {
        BoxButton(fill: on ? Theme.accentDark : .clear, stroke: on ? Theme.accent : Theme.stroke, text: on ? Theme.accent : Theme.text,
                  radius: height / 2, height: height, wide: wide, pad: wide ? 2 : 14)
    }
    /// Nút nhỏ phủ trên hình PROGRAM.
    static func glass(pad: CGFloat = 12) -> BoxButton {
        BoxButton(fill: Theme.bg.opacity(0.75), stroke: .white.opacity(0.3), text: .white, radius: 12, height: 36, wide: false, pad: pad)
    }
    static let gold = BoxButton(fill: Theme.accent, stroke: .clear, text: Theme.onAccent, radius: 14, height: 48)
}

/// Nút ô vuông ở cột phải: icon to, tên nhỏ bên dưới.
struct IconTile: View {
    let icon: String
    let label: String
    var on = false
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(icon).font(.system(size: 22))
                Text(label).font(.system(size: 12, weight: .medium)).lineLimit(2).minimumScaleFactor(0.75)
            }
            .frame(maxHeight: .infinity)
        }
        .buttonStyle(BoxButton(fill: on ? Theme.accent : tint?.opacity(0.35) ?? Theme.button,
                               stroke: on ? .clear : tint ?? Color.white.opacity(0.2),
                               text: on ? Theme.onAccent : .white, radius: 16, pad: 4))
    }
}

/// Hộp nổi giữa màn (như AlertDialog của tablet).
struct PanelBox<Content: View>: View {
    let title: String
    var width: CGFloat = 520
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 20, weight: .bold)).foregroundColor(Theme.text)
            content()
            HStack {
                Spacer()
                Button("✓  Xong", action: close).font(.system(size: 15, weight: .bold))
                    .buttonStyle(BoxButton(fill: Theme.accent, stroke: .clear, text: Theme.onAccent, height: 42, wide: false, pad: 24))
            }
        }
        .padding(22)
        .frame(width: width)
        .card(Theme.surface, radius: 22)
        .shadow(radius: 30)
    }
}

/// Ô nhập chữ cùng kiểu.
struct BoxField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(.system(size: 14)).padding(.horizontal, 10).frame(height: 36)
            .card(Theme.bg, radius: 10)
    }
}
