import simd
import SwiftUI

/// The compass, drawn pixel by pixel: a shaded octahedron (its tip on magnetic
/// north) inside a dotted ring, plus a tick and a dithered beam pointing the way
/// the phone faces. On the map it sits on the hiker's position; before a hike it
/// is shown on its own.
enum CompassSprite {
    static let size = 97
    static var center: Int { size / 2 }

    /// Angles are degrees clockwise from the top of the screen.
    /// - Parameters:
    ///   - needleAngle: where the octahedron's bright tip points: real magnetic north as seen
    ///     from the phone, so it turns as the phone turns, like a hand-held compass.
    ///   - northAngle: where the N marker sits on the ring: north on the map (or the needle's
    ///     angle when there's no map). When the hiker faces north the two line up.
    ///   - travelAngle: screen angle the phone faces; nil hides the tick and beam.
    ///   - beam: draw the dithered beam toward `travelAngle`.
    static func render(needleAngle: Double, northAngle: Double, travelAngle: Double?, beam: Bool) -> CGImage? {
        var canvas = PixelCanvas(width: size, height: size)
        let c = Double(center) + 0.5
        func dir(_ degrees: Double) -> SIMD2<Double> {
            let r = degrees * .pi / 180
            return SIMD2(sin(r), -cos(r)) // screen y points down
        }
        func put(_ p: SIMD2<Double>, _ color: RGBA) {
            canvas[Int(p.x.rounded(.down)), Int(p.y.rounded(.down))] = color
        }

        // Beam: sparse dithered light fanning out the way you face.
        if let travelAngle, beam {
            let t = dir(travelAngle)
            for y in 0..<size {
                for x in 0..<size {
                    let v = SIMD2(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                    let d = simd_length(v)
                    guard d > 23, d < Double(size) / 2 - 1 else { continue }
                    let angle = acos(max(-1, min(1, simd_dot(v / d, t)))) * 180 / .pi
                    guard angle < 20 else { continue }
                    let density = 0.5 * (1 - (d - 23) / (Double(size) / 2 - 24)) * (1 - angle / 20)
                    if Dither.on(density, x, y) { canvas[x, y] = Palette.paper }
                }
            }
        }

        // Ring: black band for contrast, dotted white circle on it.
        for y in 0..<size {
            for x in 0..<size {
                let v = SIMD2(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                let d = simd_length(v)
                if d > 18.5 && d < 22 {
                    let onDot = abs(d - 20.2) < 0.6 && Int((atan2(v.y, v.x) * 20).rounded()) % 2 == 0
                    canvas[x, y] = onDot ? Palette.paper : Palette.ink
                }
            }
        }

        // North marker on the ring.
        let nm = SIMD2(c, c) + dir(northAngle) * 20.2
        for dy in -2...2 { for dx in -2...2 { put(nm + SIMD2(Double(dx), Double(dy)), Palette.ink) } }
        for dy in -1...1 { for dx in -1...1 { put(nm + SIMD2(Double(dx), Double(dy)), Palette.paper) } }

        // Direction-of-travel tick outside the ring.
        if let travelAngle {
            let t = dir(travelAngle), side = SIMD2(-t.y, t.x)
            for r in stride(from: 23.0, through: 28.0, by: 0.5) { put(SIMD2(c, c) + t * r, Palette.paper) }
            for s in [-1.0, 1.0] {
                put(SIMD2(c, c) + t * 24 + side * 2 * s, Palette.paper)
                put(SIMD2(c, c) + t * 25 + side * 1 * s, Palette.paper)
            }
        }

        // Octahedron: four equatorial vertices (long north/south), apex toward the viewer.
        let n = dir(needleAngle), e = dir(needleAngle + 90)
        let tips = (north: n * 15, south: n * -15, east: e * 6.5, west: e * -6.5)
        let apex = SIMD3<Double>(0, 0, 7)
        let light = simd_normalize(SIMD3<Double>(-0.55, -0.65, 0.75))
        struct Face { var a: SIMD2<Double>; var b: SIMD2<Double>; var tone: Double }
        func face(_ a: SIMD2<Double>, _ b: SIMD2<Double>, north: Bool) -> Face {
            var normal = simd_cross(SIMD3(a.x, a.y, 0) - apex, SIMD3(b.x, b.y, 0) - apex)
            if normal.z < 0 { normal = -normal }
            let lit = max(0, simd_dot(simd_normalize(normal), light))
            // North half bright, south half dark: the tip you follow is the one that glows.
            return Face(a: a, b: b, tone: north ? 0.35 + 0.65 * lit : 0.04 + 0.3 * lit)
        }
        let faces = [
            face(tips.north, tips.east, north: true), face(tips.west, tips.north, north: true),
            face(tips.east, tips.south, north: false), face(tips.south, tips.west, north: false),
        ]
        let r = 18
        var owner = [Int](repeating: -1, count: (2 * r + 1) * (2 * r + 1))
        for y in -r...r {
            for x in -r...r {
                let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5) - SIMD2(0.5, 0.5)
                if let k = faces.firstIndex(where: { Raster.inTriangle(p, .zero, $0.a, $0.b) }) {
                    owner[(y + r) * (2 * r + 1) + x + r] = k
                }
            }
        }
        func inside(_ x: Int, _ y: Int) -> Bool {
            abs(x) <= r && abs(y) <= r && owner[(y + r) * (2 * r + 1) + x + r] >= 0
        }
        let cx = center, cy = center
        for y in -r...r {
            for x in -r...r {
                if inside(x, y) {
                    let edge = !inside(x + 1, y) || !inside(x - 1, y) || !inside(x, y + 1) || !inside(x, y - 1)
                    let tone = faces[owner[(y + r) * (2 * r + 1) + x + r]].tone
                    canvas[cx + x, cy + y] = edge || Dither.on(tone, cx + x, cy + y) ? Palette.paper : Palette.ink
                } else if (-1...1).contains(where: { dy in (-1...1).contains { dx in inside(x + dx, y + dy) } }) {
                    canvas[cx + x, cy + y] = Palette.ink // halo so it reads over any terrain
                }
            }
        }
        // The exact spot you're standing on.
        canvas[cx, cy] = Palette.ink

        return canvas.makeImage()
    }
}

/// Stand-alone compass for when there's no hike on screen: the octahedron turns
/// so its bright tip points to magnetic north from wherever the phone faces.
struct CompassView: View {
    /// Magnetic heading of the top of the phone; nil when there is no compass.
    let heading: Double?

    var body: some View {
        VStack(spacing: 10) {
            PixelImage(image: CompassSprite.render(
                needleAngle: -(heading ?? 0), northAngle: -(heading ?? 0), travelAngle: heading == nil ? nil : 0, beam: false
            ))
            Text(label)
                .font(.pixel(15))
                .foregroundStyle(Palette.paper.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.map { "Heading \(Int($0.rounded())) degrees \(Bearing.compassPoint($0))" } ?? "Compass unavailable")
    }

    private var label: String {
        guard let heading else { return "NO COMPASS" }
        return String(format: "%03d° %@", Int(heading.rounded()) % 360, Bearing.compassPoint(heading))
    }
}
