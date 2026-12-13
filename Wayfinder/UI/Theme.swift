import CoreGraphics
import SwiftUI

/// Two colours. Every grey on screen is made by dithering these, never by mixing them.
/// Black is the ground: on OLED iPhones black pixels are switched off, which saves battery.
enum Palette {
    static let ink = RGBA(0, 0, 0)
    static let paper = RGBA(0xFF, 0xFF, 0xFF)
}

/// Size of one "art pixel" in points. Everything snaps to this grid.
enum Pixel {
    static let size: CGFloat = 3
}

/// Ordered (Bayer 8×8) dithering: a tone in 0...1 becomes on/off pixels whose
/// density matches the tone. Thresholds are keyed to world-anchored pixel
/// coordinates so the pattern doesn't "swim" while the map pans.
enum Dither {
    private static let bayer8: [Double] = {
        var m: [[Int]] = [[0]]
        while m.count < 8 {
            let s = m.count
            m = (0..<(2 * s)).map { y in
                (0..<(2 * s)).map { x in
                    4 * m[y % s][x % s] + [[0, 2], [3, 1]][y / s][x / s]
                }
            }
        }
        return m.flatMap { $0 }.map { (Double($0) + 0.5) / 64 }
    }()

    static func threshold(_ x: Int, _ y: Int) -> Double {
        bayer8[(y & 7) * 8 + (x & 7)]
    }

    static func on(_ tone: Double, _ x: Int, _ y: Int) -> Bool {
        tone > threshold(x, y)
    }
}

struct RGBA: Hashable, Sendable {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255) }
    var cgColor: CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255) }

    static let clear = RGBA(0, 0, 0, 0)
}

/// A tiny RGBA bitmap for drawing sprites pixel by pixel.
struct PixelCanvas {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    init(width: Int, height: Int, fill: RGBA = .clear) {
        self.width = width
        self.height = height
        bytes = Array(repeating: 0, count: width * height * 4)
        if fill.a != 0 {
            for i in 0..<(width * height) { write(i, fill) }
        }
    }

    subscript(x: Int, y: Int) -> RGBA? {
        get {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let i = (y * width + x) * 4
            return RGBA(bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
        }
        set {
            guard let newValue, x >= 0, y >= 0, x < width, y < height else { return }
            write(y * width + x, newValue)
        }
    }

    private mutating func write(_ pixel: Int, _ c: RGBA) {
        // Premultiplied alpha; the palette is opaque, so only fully transparent needs care.
        let i = pixel * 4
        let a = Int(c.a)
        bytes[i] = UInt8(Int(c.r) * a / 255)
        bytes[i + 1] = UInt8(Int(c.g) * a / 255)
        bytes[i + 2] = UInt8(Int(c.b) * a / 255)
        bytes[i + 3] = c.a
    }

    func makeImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}

/// Shows a low-resolution CGImage scaled up with hard pixel edges.
struct PixelImage: View {
    let image: CGImage?
    var scale: CGFloat = Pixel.size

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        }
    }
}

/// A 50% checkerboard of art pixels, tiled: the app's "grey".
struct DitherFill: View {
    private static let tile: CGImage? = {
        var c = PixelCanvas(width: 2, height: 2, fill: Palette.ink)
        c[0, 0] = Palette.paper
        c[1, 1] = Palette.paper
        return c.makeImage()
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 1 / Pixel.size)
                .resizable(resizingMode: .tile)
                .interpolation(.none)
        }
    }
}

// MARK: - Pixel chrome

/// A rectangle with one-art-pixel notches cut from each corner, the classic pixel-art box.
struct NotchedRectangle: InsettableShape {
    var notch: CGFloat = Pixel.size
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> NotchedRectangle {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + notch, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - notch, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - notch, y: r.minY + notch))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + notch))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - notch))
        p.addLine(to: CGPoint(x: r.maxX - notch, y: r.maxY - notch))
        p.addLine(to: CGPoint(x: r.maxX - notch, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + notch, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + notch, y: r.maxY - notch))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - notch))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + notch))
        p.addLine(to: CGPoint(x: r.minX + notch, y: r.minY + notch))
        p.closeSubpath()
        return p
    }
}

extension View {
    /// Pixel panel: flat fill, hard 1-art-pixel outline, notched corners.
    func pixelPanel(_ fill: RGBA = Palette.ink, border: RGBA = Palette.paper) -> some View {
        background(NotchedRectangle().fill(fill.color))
            .overlay(NotchedRectangle().inset(by: Pixel.size / 2).stroke(border.color, lineWidth: Pixel.size))
    }
}

extension Font {
    static func pixel(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .monospaced)
    }
}

/// Solid white key with black text (primary), or black with a white outline.
struct PixelButtonStyle: ButtonStyle {
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        let inverted = filled != configuration.isPressed
        configuration.label
            .font(.pixel(16))
            .tracking(1.5)
            .foregroundStyle((inverted ? Palette.ink : Palette.paper).color)
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .pixelPanel(inverted ? Palette.paper : Palette.ink, border: Palette.paper)
    }
}

/// Press and hold to stop: a dithered bar fills while the finger stays down,
/// so a bump in a pocket can't end the hike.
struct HoldToStopButton: View {
    var duration: Double = 1.5
    var action: () -> Void

    @State private var progress = 0.0
    @State private var holding = false
    @State private var completions = 0

    var body: some View {
        ZStack(alignment: .leading) {
            GeometryReader { geo in
                DitherFill()
                    .frame(width: geo.size.width * progress)
                    .clipped()
            }
            Text(holding ? "KEEP HOLDING" : "HOLD TO STOP")
                .font(.pixel(16))
                .tracking(1.5)
                .foregroundStyle(Palette.paper.color)
                .padding(.horizontal, 6)
                .background(Palette.ink.color)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 48)
        .clipShape(NotchedRectangle())
        .pixelPanel(Palette.ink, border: Palette.paper)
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
