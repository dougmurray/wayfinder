import SwiftUI

/// Screen angles for the compass, in degrees clockwise from the top of the screen.
struct CompassAngles: Equatable {
    /// Where the octahedron's orange tip points: real magnetic north as seen from the phone,
    /// so it turns as the phone turns, like a hand-held compass.
    var needle: Double
    /// Where the N mark sits on the ring: magnetic north on the (north-up) map.
    var north: Double
    /// Which way the phone faces on the map; nil hides the tick and beam.
    var travel: Double?

    /// On the map: the map is north-up, so magnetic north on it is `declination` clockwise from
    /// up. When the hiker faces north the needle lines up with the N mark.
    static func onMap(magneticHeading: Double?, declination: Double, tracking: Bool) -> CompassAngles {
        CompassAngles(
            needle: magneticHeading.map { -$0 } ?? declination,
            north: declination,
            travel: tracking ? magneticHeading.map { Bearing.normalized($0 + declination) } : nil
        )
    }

    /// On its own (no map): the ring turns with the needle, like a real compass card.
    static func standalone(magneticHeading: Double?) -> CompassAngles {
        let n = -(magneticHeading ?? 0)
        return CompassAngles(needle: n, north: n, travel: magneticHeading == nil ? nil : 0)
    }
}

/// The compass: an octahedron seen from above (north half orange, south half blue-grey, faces
/// lit from the north-west) inside a ticked ring, with a tick and a soft beam toward where the
/// phone faces. Drawn as vector shapes so it stays sharp at any size.
struct CompassDial: View {
    var angles: CompassAngles
    var showBeam = true
    var radius: CGFloat = 30

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = radius
            func dir(_ degrees: Double) -> CGVector {
                let a = degrees * .pi / 180
                return CGVector(dx: sin(a), dy: -cos(a)) // screen y points down
            }
            func at(_ d: CGVector, _ dist: CGFloat) -> CGPoint { CGPoint(x: c.x + d.dx * dist, y: c.y + d.dy * dist) }

            if let travel = angles.travel, showBeam {
                var beam = Path()
                beam.move(to: c)
                beam.addArc(center: c, radius: r * 3.2,
                            startAngle: .degrees(travel - 90 - 22), endAngle: .degrees(travel - 90 + 22), clockwise: false)
                beam.closeSubpath()
                ctx.fill(beam, with: .color(Palette.text.color.opacity(0.13)))
            }

            let disc = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.fill(disc, with: .color(Palette.ground.color.opacity(0.6)))
            ctx.stroke(disc, with: .color(Palette.text.color.opacity(0.85)), lineWidth: 1)
            for k in 0..<12 {
                let d = dir(angles.north + Double(k) * 30)
                var tick = Path()
                tick.move(to: at(d, r))
                tick.addLine(to: at(d, r - (k % 3 == 0 ? 6 : 3)))
                ctx.stroke(tick, with: .color(Palette.text.color.opacity(0.85)), lineWidth: 1)
            }
            ctx.draw(Text("N").font(.hud(11, weight: .medium)).foregroundStyle(Palette.text.color),
                     at: at(dir(angles.north), r + 10))

            if let travel = angles.travel {
                var tick = Path()
                let d = dir(travel)
                tick.move(to: at(d, r + 3))
                tick.addLine(to: at(d, r + 11))
                ctx.stroke(tick, with: .color(Palette.accent.color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }

            // Octahedron: long north–south axis, apex toward the viewer, so each half shows a lit
            // (west) and a shaded (east) face.
            let n = dir(angles.needle), e = dir(angles.needle + 90)
            let len = r * 0.68, half = r * 0.28
            let north = at(n, len), south = at(n, -len), east = at(e, half), west = at(e, -half)
            func face(_ a: CGPoint, _ b: CGPoint, _ colour: RGBA) {
                var p = Path()
                p.move(to: a); p.addLine(to: b); p.addLine(to: c); p.closeSubpath()
                ctx.fill(p, with: .color(colour.color))
            }
            face(north, west, Palette.northLit)
            face(north, east, Palette.northShade)
            face(south, west, Palette.southLit)
            face(south, east, Palette.southShade)
            var outline = Path()
            outline.move(to: north); outline.addLine(to: east); outline.addLine(to: south); outline.addLine(to: west)
            outline.closeSubpath()
            ctx.stroke(outline, with: .color(Palette.compassEdge.color), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
        .frame(width: radius * 2 + 30, height: radius * 2 + 30)
        .allowsHitTesting(false)
    }
}

/// Stand-alone compass for when there's no hike on screen.
struct CompassView: View {
    /// Magnetic heading of the top of the phone; nil when there is no compass.
    let heading: Double?

    var body: some View {
        VStack(spacing: 14) {
            CompassDial(angles: .standalone(magneticHeading: heading), showBeam: false, radius: 64)
            Text(label)
                .font(.hud(15))
                .foregroundStyle(Palette.text.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.map { "Heading \(Int($0.rounded())) degrees \(Bearing.compassPoint($0))" } ?? "Compass unavailable")
    }

    private var label: String {
        guard let heading else { return "No compass" }
        return String(format: "%03d° %@", Int(heading.rounded()) % 360, Bearing.compassPoint(heading))
    }
}
