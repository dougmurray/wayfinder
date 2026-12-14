import CoreGraphics
import SwiftUI

/// "Dusk relief": low-saturation blues for land and chrome, muted orange for what you act on
/// (your track, the compass's north half, Hold to stop). Grounds stay dark: OLED pixels
/// showing near-black use the least power.
enum Palette {
    // Chrome
    static let ground = RGBA(0x11, 0x1A, 0x21)      // app background
    static let rule = RGBA(0x2D, 0x3B, 0x45)        // dividers, outlines
    static let text = RGBA(0xEA, 0xD8, 0xC4)        // primary text (warm cream)
    static let textDim = RGBA(0x9A, 0xA8, 0xB2)     // units, captions
    static let sun = RGBA(0xC7, 0x9A, 0x72)         // sunrise/sunset
    static let accent = RGBA(0xE3, 0x96, 0x5A)      // track, Hold to stop, active states
    static let accentDeep = RGBA(0xC9, 0x8A, 0x55)  // filled buttons
    static let accentText = RGBA(0xF0, 0xC9, 0xA5)

    // Map: height ramp, valley to summit. Blue through the middle so most ground reads cool;
    // warm sand is kept for the upper ridges and summits.
    static let heightRamp: [(Double, RGBA)] = [
        (0.00, RGBA(0x1D, 0x32, 0x42)),
        (0.45, RGBA(0x3D, 0x56, 0x68)),
        (0.65, RGBA(0x5D, 0x70, 0x80)),
        (0.80, RGBA(0x93, 0x80, 0x6A)),
        (1.00, RGBA(0xD2, 0xB0, 0x8B)),
    ]
    static let flatGround = RGBA(0x34, 0x4A, 0x58)  // before/without elevation data
    static let fog = RGBA(0x18, 0x23, 0x2B)
    static let contour = RGBA(0x0E, 0x17, 0x1E)
    static let forest = RGBA(0x2E, 0x4A, 0x46)
    static let water = RGBA(0x2F, 0x58, 0x78)
    static let river = RGBA(0x7F, 0xB0, 0xD2)
    static let trail = RGBA(0xEC, 0xDC, 0xC8)
    static let road = RGBA(0xC9, 0xBB, 0xA9)
    static let lineHalo = RGBA(0x11, 0x1A, 0x21, 150)

    // Compass faces
    static let northLit = RGBA(0xEA, 0xA6, 0x6A)
    static let northShade = RGBA(0xC0, 0x7C, 0x45)
    static let southLit = RGBA(0x7D, 0x93, 0xA3)
    static let southShade = RGBA(0x4F, 0x65, 0x76)
    static let compassEdge = RGBA(0xF6, 0xEC, 0xE1)
}

struct RGBA: Hashable, Sendable {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255) }
}

extension Font {
    /// Monospaced, light-touch HUD type.
    static func hud(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Filled orange key (primary) or a thin cream outline (secondary).
struct HUDButtonStyle: ButtonStyle {
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.hud(15, weight: .medium))
            .tracking(2)
            .foregroundStyle((filled ? Palette.ground : Palette.text).color)
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(filled ? Palette.accentDeep.color : Palette.ground.color.opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(filled ? .clear : Palette.text.color.opacity(0.6), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// A small dark rounded label that sits over the map.
struct MapChip<Content: View>: View {
    var tint: RGBA = Palette.text
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(.hud(12))
            .foregroundStyle(tint.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.ground.color.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.rule.color, lineWidth: 1))
    }
}

/// Orange halftone dots, the fill of Hold to stop.
struct HalftoneFill: View {
    var spacing: CGFloat = 6
    var radius: CGFloat = 1.8

    var body: some View {
        Canvas { ctx, size in
            var y = spacing / 2 + 1
            var row = 0
            while y < size.height {
                var x = spacing / 2 + 1 + (row.isMultiple(of: 2) ? 0 : spacing / 2)
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                             with: .color(Palette.accent.color))
                    x += spacing
                }
                y += spacing
                row += 1
            }
        }
    }
}

/// Press and hold to stop: halftone dots fill the button while the finger stays down,
/// so a bump in a pocket can't end the hike.
struct HoldToStopButton: View {
    var duration: Double = 1.5
    var action: () -> Void

    @State private var progress = 0.0
    @State private var holding = false
    @State private var completions = 0

    var body: some View {
        ZStack {
            GeometryReader { geo in
                HalftoneFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .frame(width: geo.size.width * progress, alignment: .leading)
                    .clipped()
            }
            Text(holding ? "Keep holding" : "Hold to stop")
                .font(.hud(15, weight: .medium))
                .tracking(3)
                .foregroundStyle(Palette.accentText.color)
                .padding(.horizontal, 8)
                .background(Palette.ground.color.opacity(holding ? 0.85 : 0))
        }
        .frame(height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.accent.color, lineWidth: 1))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: duration, maximumDistance: 40) {
            completions += 1
            action()
        } onPressingChanged: { pressing in
            holding = pressing
            if pressing {
                withAnimation(.linear(duration: duration)) { progress = 1 }
            } else {
                withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
            }
        }
        .sensoryFeedback(.impact(weight: .heavy), trigger: completions)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stop hike")
        .accessibilityHint("Press and hold to stop tracking.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}
