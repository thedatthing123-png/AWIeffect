import SwiftUI

enum Theme {
    static let background = Color(hex: 0x101116)
    static let surface = Color(hex: 0x191B23)
    static let raised = Color(hex: 0x242632)
    static let stage = Color(hex: 0x090A0E)
    static let stroke = Color(hex: 0xB6B6DA, opacity: 0.19)
    static let accent = Color(hex: 0x7667BA)
    static let accentGlow = Color(hex: 0xC5B9F4)
    static let keyframe = Color(hex: 0xD1C6FE)
    static let playhead = Color(hex: 0x7EE7CB)
    static let text = Color(hex: 0xF2F0F7)
    static let textDim = Color(hex: 0xABAFC0)
    static let shell = LinearGradient(colors: [Color(hex: 0x1C1C29), background, stage],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let panel = LinearGradient(colors: [raised, surface], startPoint: .top, endPoint: .bottom)
    static let action = LinearGradient(colors: [Color(hex: 0x7971C4), Color(hex: 0x54477F)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
    static let danger = Color(hex: 0xFF5C7A)
    static let warning = Color(hex: 0xFFC75C)
    static let ok = Color(hex: 0x5CFFB0)

    static let corner: CGFloat = 14

    static func tagColor(_ t: LayerTag) -> Color {
        switch t {
        case .purple: return Color(hex: 0x9B5CFF)
        case .blue: return Color(hex: 0x5C8CFF)
        case .teal: return Color(hex: 0x3FD6C6)
        case .pink: return Color(hex: 0xFF5CA8)
        case .amber: return Color(hex: 0xFFB84D)
        case .green: return Color(hex: 0x5CD67A)
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    init(_ c: RGBA) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) }

    var rgba: RGBA {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(Double(r), Double(g), Double(b), Double(a))
    }
}

/// Satin panel surface with a crisp edge and predictable contrast against the canvas.
struct GlassPanel: ViewModifier {
    var radius: CGFloat = Theme.corner
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.panel)
            )
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.stroke).allowsHitTesting(false))
    }
}

extension View {
    func glass(radius: CGFloat = Theme.corner) -> some View { modifier(GlassPanel(radius: radius)) }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.action)
                    .opacity(configuration.isPressed ? 0.78 : 1)
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Square tool tile used in bottom panels.
struct ToolTile: View {
    let icon: String
    let title: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(active ? Theme.accentGlow : Theme.text)
            .frame(minWidth: 58, maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(active ? Theme.accent.opacity(0.18) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Keyframe diamond toggle.
struct KeyframeDiamond: View {
    let filled: Bool
    let animated: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: filled ? "diamond.fill" : "diamond")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(filled || animated ? Theme.keyframe : Theme.textDim)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filled ? "Remove keyframe" : "Add keyframe")
    }
}

func formatTimecode(_ t: Double, fps: Double) -> String {
    let total = max(0, t)
    let s = Int(total)
    let f = Int(((total - Double(s)) * fps).rounded(.down))
    return String(format: "%02d:%02d:%02d", s / 60, s % 60, f)
}
