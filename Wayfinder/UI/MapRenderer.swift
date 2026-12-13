import CoreGraphics
import Foundation

/// What part of the world the map shows, in art pixels.
struct MapViewport: Hashable {
    var center: MeterPoint
    var metersPerPixel: Double
    var width: Int
    var height: Int

    /// Bitmap coordinates (CoreGraphics: origin bottom-left, y up, same as north).
    func bitmapPoint(_ p: MeterPoint) -> CGPoint {
        CGPoint(
            x: (p.x - center.x) / metersPerPixel + Double(width) / 2,
            y: (p.y - center.y) / metersPerPixel + Double(height) / 2
        )
    }

    /// Screen coordinates in art pixels (origin top-left, y down).
    func screenPixel(_ p: MeterPoint) -> CGPoint {
        let b = bitmapPoint(p)
        return CGPoint(x: b.x, y: Double(height) - b.y)
    }

    /// Visible area in meters, with a margin so lines entering from off-screen still draw.
    var visibleBounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let hw = Double(width) / 2 * metersPerPixel + 4 * metersPerPixel
        let hh = Double(height) / 2 * metersPerPixel + 4 * metersPerPixel
        return (center.x - hw, center.y - hh, center.x + hw, center.y + hh)
    }
}

/// Draws the offline map and the hike track into a small bitmap with
/// anti-aliasing off, which `PixelImage` then scales up with hard edges.
enum MapRenderer {
    /// Grid spacing that lands every ~25+ art pixels; doubles as the scale bar.
    static func gridSpacing(metersPerPixel: Double) -> Double {
        let steps: [Double] = [50, 100, 250, 500, 1_000, 2_500, 5_000, 10_000]
        return steps.first { $0 / metersPerPixel >= 25 } ?? 20_000
    }

    static func render(map: OfflineMap?, hike: HikeSession?, viewport vp: MapViewport) -> CGImage? {
        guard vp.width > 0, vp.height > 0,
              let ctx = CGContext(
                  data: nil, width: vp.width, height: vp.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        ctx.setShouldAntialias(false)
        ctx.setAllowsAntialiasing(false)
        ctx.setLineCap(.square)
        ctx.setLineJoin(.miter)
        ctx.interpolationQuality = .none

        ctx.setFillColor(Palette.paper.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: vp.width, height: vp.height))

        drawGrid(ctx, vp)
        if let map { drawMap(ctx, map, vp) }
        if let hike { drawTrack(ctx, hike, vp) }

        return ctx.makeImage()
    }

    private static func drawGrid(_ ctx: CGContext, _ vp: MapViewport) {
        let spacing = gridSpacing(metersPerPixel: vp.metersPerPixel)
        let b = vp.visibleBounds
        ctx.setStrokeColor(Palette.paperDark.cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [1, 2])
        var x = (b.minX / spacing).rounded(.down) * spacing
        while x <= b.maxX {
            let px = vp.bitmapPoint(MeterPoint(x: x, y: 0)).x.rounded(.down) + 0.5
            ctx.strokeLineSegments(between: [CGPoint(x: px, y: 0), CGPoint(x: px, y: Double(vp.height))])
            x += spacing
        }
        var y = (b.minY / spacing).rounded(.down) * spacing
        while y <= b.maxY {
            let py = vp.bitmapPoint(MeterPoint(x: 0, y: y)).y.rounded(.down) + 0.5
            ctx.strokeLineSegments(between: [CGPoint(x: 0, y: py), CGPoint(x: Double(vp.width), y: py)])
            y += spacing
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private static func drawMap(_ ctx: CGContext, _ map: OfflineMap, _ vp: MapViewport) {
        let b = vp.visibleBounds
        let farOut = vp.metersPerPixel > 30

        for f in map.features {
            guard Double(f.maxX) >= b.minX, Double(f.minX) <= b.maxX,
                  Double(f.maxY) >= b.minY, Double(f.minY) <= b.maxY else { continue }
            if farOut && f.kind == .stream { continue }

            let path = makePath(f.coords, vp, closed: f.kind.isArea)
            ctx.addPath(path)
            switch f.kind {
            case .forest:
                ctx.setFillColor(Palette.forest.cgColor)
                ctx.fillPath()
            case .water:
                ctx.setFillColor(Palette.water.cgColor)
                ctx.fillPath()
            case .river:
                stroke(ctx, Palette.water, width: 2)
            case .stream:
                stroke(ctx, Palette.water, width: 1)
            case .majorRoad:
                stroke(ctx, Palette.road, width: 2)
            case .minorRoad:
                stroke(ctx, Palette.road, width: 1)
            case .track:
                stroke(ctx, Palette.trail, width: 1, dash: [3, 1])
            case .trail:
                stroke(ctx, Palette.trail, width: 1, dash: [2, 2])
            }
        }

        // Peaks: small ink triangles.
        ctx.setFillColor(Palette.ink.cgColor)
        for peak in map.peaks {
            let p = vp.bitmapPoint(MeterPoint(x: Double(peak.x), y: Double(peak.y)))
            guard p.x >= -3, p.y >= -3, p.x <= Double(vp.width) + 3, p.y <= Double(vp.height) + 3 else { continue }
            let x = p.x.rounded(.down), y = p.y.rounded(.down)
            ctx.fill(CGRect(x: x - 2, y: y - 1, width: 5, height: 1))
            ctx.fill(CGRect(x: x - 1, y: y, width: 3, height: 1))
            ctx.fill(CGRect(x: x, y: y + 1, width: 1, height: 1))
        }
    }

    struct Breadcrumb: Equatable {
        /// Bitmap pixel (CoreGraphics orientation) of the crumb's lower-left corner.
        var x: Int
        var y: Int
        /// Placed from steps counted while the app was asleep.
        var estimated: Bool
    }

    /// Art pixels between crumbs. Fixed on screen so the trail reads the same at every zoom.
    static let crumbSpacing = 5.0
    static let estimatedCrumbSpacing = 8.0

    /// Evenly spaced crumbs along the track. No crumbs bridge an "I'm here" correction.
    static func breadcrumbs(for points: [TrackPoint], in vp: MapViewport) -> [Breadcrumb] {
        var crumbs: [Breadcrumb] = []
        var sinceLast = 0.0 // distance travelled since the previous crumb
        var lastKey: (Int, Int)?

        for (prev, next) in zip(points, points.dropFirst()) {
            if next.source == .corrected {
                sinceLast = 0
                continue
            }
            let estimated = next.source == .estimated
            let spacing = estimated ? estimatedCrumbSpacing : crumbSpacing
            let a = vp.bitmapPoint(prev.position), b = vp.bitmapPoint(next.position)
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0 else { continue }

            var t = max(0, spacing - sinceLast)
            while t <= length {
                let x = Int((a.x + (b.x - a.x) * t / length).rounded(.down))
                let y = Int((a.y + (b.y - a.y) * t / length).rounded(.down))
                if lastKey.map({ $0 != (x, y) }) ?? true {
                    crumbs.append(Breadcrumb(x: x, y: y, estimated: estimated))
                    lastKey = (x, y)
                }
                t += spacing
            }
            sinceLast = length - (t - spacing)
        }
        return crumbs
    }

    private static func drawTrack(_ ctx: CGContext, _ hike: HikeSession, _ vp: MapViewport) {
        let points = hike.points
        guard let first = points.first else { return }

        let w = Double(vp.width), h = Double(vp.height)
        for crumb in breadcrumbs(for: points, in: vp) {
            let x = Double(crumb.x), y = Double(crumb.y)
            guard x >= -3, y >= -3, x <= w + 3, y <= h + 3 else { continue }
            if crumb.estimated {
                // Lighter and sparser: this stretch is a guess along the last heading.
                ctx.setFillColor(Palette.redLight.cgColor)
                ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
            } else {
                // 2×2 crumb with a hard 1-pixel shadow down and to the right (bitmap y is up).
                ctx.setFillColor(Palette.ink.cgColor)
                ctx.fill(CGRect(x: x + 1, y: y - 1, width: 2, height: 2))
                ctx.setFillColor(Palette.red.cgColor)
                ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }

        // Start marker: green square outlined in ink.
        let s = vp.bitmapPoint(first.position)
        let sx = s.x.rounded(.down), sy = s.y.rounded(.down)
        ctx.setFillColor(Palette.ink.cgColor)
        ctx.fill(CGRect(x: sx - 2, y: sy - 2, width: 5, height: 5))
        ctx.setFillColor(Palette.green.cgColor)
        ctx.fill(CGRect(x: sx - 1, y: sy - 1, width: 3, height: 3))
    }

    private static func makePath(_ coords: [Int32], _ vp: MapViewport, closed: Bool) -> CGPath {
        let path = CGMutablePath()
        var last: CGPoint?
        let count = coords.count / 2
        for i in 0..<count {
            let p = vp.bitmapPoint(MeterPoint(x: Double(coords[2 * i]), y: Double(coords[2 * i + 1])))
            if let l = last {
                // Skip points that land within the same art pixel: the main cost when zoomed out.
                if i != count - 1, abs(p.x - l.x) < 1, abs(p.y - l.y) < 1 { continue }
                path.addLine(to: p)
            } else {
                path.move(to: p)
            }
            last = p
        }
        if closed { path.closeSubpath() }
        return path
    }

    private static func stroke(_ ctx: CGContext, _ color: RGBA, width: CGFloat, dash: [CGFloat] = []) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineDash(phase: 0, lengths: dash)
        ctx.strokePath()
    }
}

/// The hiker: a red chevron pointing along the current (true) heading.
enum HikerSprite {
    static let size = 13

    static func render(trueHeading: Double?) -> CGImage? {
        var canvas = PixelCanvas(width: size, height: size)
        let c = Double(size) / 2
        let a = (trueHeading ?? 0) * .pi / 180
        func rot(_ x: Double, _ y: Double) -> SIMD2<Double> {
            // (x right, y up) rotated clockwise by heading, then flipped to screen y-down.
            SIMD2(x * cos(a) + y * sin(a), -(-x * sin(a) + y * cos(a)))
        }

        var inside = Array(repeating: false, count: size * size)
        if trueHeading == nil {
            for y in 0..<size { for x in 0..<size where hypot(Double(x) + 0.5 - c, Double(y) + 0.5 - c) <= 3.6 {
                inside[y * size + x] = true
            } }
        } else {
            let tip = rot(0, 5.5), left = rot(-4.2, -4.2), right = rot(4.2, -4.2), notch = rot(0, -1.8)
            for y in 0..<size {
                for x in 0..<size {
                    let p = SIMD2(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                    if Raster.inTriangle(p, tip, left, notch) || Raster.inTriangle(p, tip, notch, right) {
                        inside[y * size + x] = true
                    }
                }
            }
        }

        for y in 0..<size {
            for x in 0..<size {
                if inside[y * size + x] {
                    canvas[x, y] = Palette.red
                } else if [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains(where: {
                    $0.0 >= 0 && $0.1 >= 0 && $0.0 < size && $0.1 < size && inside[$0.1 * size + $0.0]
                }) {
                    canvas[x, y] = Palette.ink
                }
            }
        }
        return canvas.makeImage()
    }
}

enum Raster {
    static func inTriangle(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Bool {
        func side(_ p1: SIMD2<Double>, _ p2: SIMD2<Double>, _ p3: SIMD2<Double>) -> Double {
            (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
        }
        let d1 = side(p, a, b), d2 = side(p, b, c), d3 = side(p, c, a)
        let hasNeg = d1 < 0 || d2 < 0 || d3 < 0
        let hasPos = d1 > 0 || d2 > 0 || d3 > 0
        return !(hasNeg && hasPos)
    }
}
