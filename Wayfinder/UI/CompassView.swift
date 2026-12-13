import simd
import SwiftUI

/// Pixel-art compass: an octahedron seen from above, its north half red,
/// turning so its red tip always points to magnetic north.
struct CompassView: View {
    /// Magnetic heading of the top of the phone; nil when there is no compass.
    let heading: Double?

    var body: some View {
        VStack(spacing: 6) {
            PixelImage(image: OctahedronSprite.render(heading: heading ?? 0))
            Text(label)
                .font(.pixel(13))
                .foregroundStyle(Palette.paper.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.map { "Heading \(Int($0.rounded())) degrees \(Bearing.compassPoint($0))" } ?? "Compass unavailable")
    }

    private var label: String {
        guard let heading else { return "NO COMPASS" }
        let deg = Int(heading.rounded()) % 360
        return String(format: "%03d° %@", deg, Bearing.compassPoint(heading))
    }
}

enum OctahedronSprite {
    static let size = 41

    /// Rasterises the compass at a given heading. Cheap (41×41) so it can run on every compass update.
    static func render(heading: Double) -> CGImage? {
        var canvas = PixelCanvas(width: size, height: size)
        let c = Double(size) / 2

        // Screen direction of north: rotated *against* the phone's heading.
        let phi = -heading * .pi / 180
        let northAxis = SIMD2(sin(phi), -cos(phi)) // screen y points down
        let eastAxis = SIMD2(cos(phi), sin(phi))
        func screen(east: Double, north: Double) -> SIMD2<Double> { eastAxis * east + northAxis * north }

        // Dial: ring + tick marks every 45°, north tick in red.
        for y in 0..<size {
            for x in 0..<size {
                let d = hypot(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                if d > 18.6 && d <= 20.2 { canvas[x, y] = Palette.ink }
                else if d > 17.6 && d <= 18.6 { canvas[x, y] = Palette.paperDark }
                else if d <= 17.6 { canvas[x, y] = Palette.panel }
            }
        }
        for i in 0..<8 {
            let a = Double(i) * .pi / 4
            let isNorth = i == 0
            for r in stride(from: 15.5, through: isNorth ? 17.5 : 16.5, by: 1) {
                let p = screen(east: sin(a) * r, north: cos(a) * r)
                let px = Int((c + p.x).rounded(.down)), py = Int((c + p.y).rounded(.down))
                canvas[px, py] = isNorth ? Palette.red : Palette.paper
                if isNorth { canvas[px + 1, py] = Palette.red }
            }
        }

        // Octahedron: four equatorial vertices (long north/south, short east/west), apex toward the viewer.
        let apexHeight = 6.0
        let n = screen(east: 0, north: 14), s = screen(east: 0, north: -14)
        let e = screen(east: 5.5, north: 0), w = screen(east: -5.5, north: 0)
        let top = SIMD3(0.0, 0.0, apexHeight)
        func v3(_ p: SIMD2<Double>) -> SIMD3<Double> { SIMD3(p.x, p.y, 0) }

        struct Face { var a: SIMD2<Double>; var b: SIMD2<Double>; var normal: SIMD3<Double>; var north: Bool }
        func face(_ a: SIMD2<Double>, _ b: SIMD2<Double>, north: Bool) -> Face {
            var nrm = cross(v3(a) - top, v3(b) - top)
            if nrm.z < 0 { nrm = -nrm }
            return Face(a: a, b: b, normal: normalize(nrm), north: north)
        }
        let faces = [face(n, e, north: true), face(w, n, north: true), face(e, s, north: false), face(s, w, north: false)]

        // Light from the upper left, fixed to the screen, so facets shift shade as the compass turns.
        let light = normalize(SIMD3(-0.55, -0.65, 0.75))
        var inside = Array(repeating: false, count: size * size)

        for y in 0..<size {
            for x in 0..<size {
                let p = SIMD2(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                guard let f = faces.first(where: { Raster.inTriangle(p, .zero, $0.a, $0.b) }) else { continue }
                inside[y * size + x] = true
                let lit = dot(f.normal, light)
                let shade = lit > 0.8 ? 2 : lit > 0.55 ? 1 : 0
                let ramp = f.north ? [Palette.redDark, Palette.red, Palette.redLight] : [Palette.road, Palette.paperDark, Palette.paper]
                canvas[x, y] = ramp[shade]
            }
        }

        // Hard outline around the solid.
        for y in 0..<size {
            for x in 0..<size where !inside[y * size + x] {
                let neighbours = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                if neighbours.contains(where: { $0.0 >= 0 && $0.1 >= 0 && $0.0 < size && $0.1 < size && inside[$0.1 * size + $0.0] }) {
                    canvas[x, y] = Palette.ink
                }
            }
        }
        // Pivot pin.
        canvas[Int(c), Int(c)] = Palette.ink

        return canvas.makeImage()
    }
}
