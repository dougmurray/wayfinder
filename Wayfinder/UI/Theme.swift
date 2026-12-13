import CoreGraphics
import SwiftUI

/// A small, fixed palette. Everything on screen uses only these colors.
enum Palette {
    static let ink = RGBA(0x1B, 0x1C, 0x22)       // outlines, text on light
    static let night = RGBA(0x2A, 0x2D, 0x3A)     // app background
    static let panel = RGBA(0x3D, 0x41, 0x52)     // panels
    static let paper = RGBA(0xE9, 0xE1, 0xC3)     // map ground, text on dark
    static let paperDark = RGBA(0xCF, 0xC4, 0x9F) // grid lines, shadows on paper
    static let forest = RGBA(0x8F, 0xB0, 0x6A)
    static let water = RGBA(0x5B, 0x8F, 0xC4)
    static let trail = RGBA(0x8A, 0x55, 0x2E)
    static let road = RGBA(0x6B, 0x6B, 0x74)
    static let red = RGBA(0xD9, 0x48, 0x3B)       // track, north, Stop
    static let redDark = RGBA(0x9A, 0x2B, 0x26)
    static let redLight = RGBA(0xF0, 0x86, 0x70)
    static let sun = RGBA(0xF2, 0xB5, 0x3A)
    static let green = RGBA(0x5F, 0xA8, 0x4C)     // Start
}

/// Size of one "art pixel" in points. Everything snaps to this grid.
enum Pixel {
    static let size: CGFloat = 3
}

struct RGBA: Hashable, Sendable {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255) }
    var cgColor: CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255) }
}

/// A tiny RGBA bitmap for drawing sprites pixel by pixel.
struct PixelCanvas {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    init(width: Int, height: Int, fill: RGBA = RGBA(0, 0, 0, 0)) {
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

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: CGFloat(image.width) * Pixel.size, height: CGFloat(image.height) * Pixel.size)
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
    func pixelPanel(_ fill: RGBA = Palette.panel, border: RGBA = Palette.ink) -> some View {
        background(NotchedRectangle().fill(fill.color))
            .overlay(NotchedRectangle().inset(by: Pixel.size / 2).stroke(border.color, lineWidth: Pixel.size))
    }
}

extension Font {
    static func pixel(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .monospaced)
    }
}

struct PixelButtonStyle: ButtonStyle {
    var fill: RGBA
    var text: RGBA = Palette.paper

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.pixel(18))
            .foregroundStyle(text.color)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .pixelPanel(fill)
            // Hard drop shadow that disappears when pressed, like a physical key.
            .background(NotchedRectangle().fill(Palette.ink.color).offset(x: Pixel.size, y: Pixel.size))
            .offset(x: pressed ? Pixel.size : 0, y: pressed ? Pixel.size : 0)
    }
}
