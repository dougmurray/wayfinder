import CoreGraphics
import Foundation
import SwiftUI

/// What part of the world the map shows, in terrain pixels (`MapRenderer.pointsPerPixel` points each).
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

    /// Screen coordinates in terrain pixels (origin top-left, y down).
    func screenPixel(_ p: MeterPoint) -> CGPoint {
        let b = bitmapPoint(p)
        return CGPoint(x: b.x, y: Double(height) - b.y)
    }

    /// Screen coordinates in points, for SwiftUI overlays and the vector line layer.
    func screenPoint(_ p: MeterPoint) -> CGPoint {
        let s = screenPixel(p)
        return CGPoint(x: s.x * MapRenderer.pointsPerPixel, y: s.y * MapRenderer.pointsPerPixel)
    }

    /// Centre of screen pixel (px, py), top-left origin, in local meters.
    func meters(px: Int, py: Int) -> MeterPoint {
        MeterPoint(
            x: center.x + (Double(px) + 0.5 - Double(width) / 2) * metersPerPixel,
            y: center.y - (Double(py) + 0.5 - Double(height) / 2) * metersPerPixel
        )
    }

    /// Visible area in meters, with a margin so lines entering from off-screen still draw.
    var visibleBounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let hw = Double(width) / 2 * metersPerPixel + 4 * metersPerPixel
        let hh = Double(height) / 2 * metersPerPixel + 4 * metersPerPixel
        return (center.x - hw, center.y - hh, center.x + hw, center.y + hh)
    }
}

/// Draws the "Dusk relief" map in two layers:
/// - `terrain`: a small colour bitmap (2 pt per pixel, scaled up smoothly) with land coloured by
///   height, hillshade, contours, forest and water, then greyed and darkened away from where the
///   hiker is and has been ("fog of war", but the map stays readable everywhere);
/// - `lines`: trails, roads, rivers, breadcrumbs as vector paths in points, drawn by a SwiftUI
///   `Canvas` on top so they stay crisp at any zoom.
enum MapRenderer {
    /// Points per terrain pixel. The terrain is smooth, so it needn't be full resolution.
    static let pointsPerPixel: CGFloat = 2

    /// A round distance that spans ~25+ terrain pixels; used for the scale label.
    static func gridSpacing(metersPerPixel: Double) -> Double {
        let steps: [Double] = [50, 100, 250, 500, 1_000, 2_500, 5_000, 10_000]
        return steps.first { $0 / metersPerPixel >= 25 } ?? 20_000
    }

    /// Contour spacing for the zoom level; every 5th line is an index contour, drawn stronger.
    static func contourInterval(metersPerPixel: Double) -> Double {
        switch metersPerPixel {
        case ..<3: 10
        case ..<8: 20
        case ..<20: 50
        case ..<50: 100
        default: 200
        }
    }

    // MARK: - Terrain

    static func terrain(map: OfflineMap?, elevation: ElevationGrid?, hike: HikeSession?, viewport vp: MapViewport) -> CGImage? {
        let w = vp.width, h = vp.height
        guard w > 0, h > 0 else { return nil }
        let vis = visibility(points: hike?.points ?? [], hiker: hike?.position, viewport: vp, everywhere: hike == nil)
        let masks = map.map { areaMasks($0, vp) }
        let heights = elevation.map { grid in
            (0..<(w * h)).map { i in grid.height(at: vp.meters(px: i % w, py: i / w)) ?? .nan }
        }
        let low = elevation?.low ?? 0
        let span = max(1, (elevation?.high ?? 1) - low)
        let mpp = vp.metersPerPixel
        let interval = contourInterval(metersPerPixel: mpp)
        // Light from the north-west, the cartographic convention, so hills read as raised.
        let sun = (x: -0.6, y: 0.6, z: 0.53)

        var out = [UInt8](repeating: 255, count: w * h * 4)
        for py in 0..<h {
            for px in 0..<w {
                let i = py * w + px
                var c = Colour(Palette.flatGround)

                if let heights, !heights[i].isNaN {
                    let hc = heights[i]
                    func at(_ x: Int, _ y: Int) -> Double {
                        let v = heights[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)]
                        return v.isNaN ? hc : v
                    }
                    c = ramp((hc - low) / span)

                    // Slope measured across at least one grid cell: neighbouring pixels inside one
                    // bilinear cell share a slope, which shades as visible squares when zoomed in.
                    let m = vp.meters(px: px, py: py)
                    let d = max(mpp, elevation?.spacing ?? mpp)
                    func hAt(_ dx: Double, _ dy: Double) -> Double {
                        elevation?.height(at: MeterPoint(x: m.x + dx, y: m.y + dy)) ?? hc
                    }
                    let dzdx = (hAt(d, 0) - hAt(-d, 0)) / (2 * d)
                    let dzdn = (hAt(0, d) - hAt(0, -d)) / (2 * d)
                    let k = 3.0 // vertical exaggeration, so gentle slopes still read
                    let n = (x: -dzdx * k, y: -dzdn * k)
                    let shade = max(0, (n.x * sun.x + n.y * sun.y + sun.z) / sqrt(n.x * n.x + n.y * n.y + 1))
                    c = c.scaled(0.55 + 0.8 * shade) // flat ground (~0.53) stays close to the ramp colour

                    let band = (hc / interval).rounded(.down)
                    let right = (at(px + 1, py) / interval).rounded(.down)
                    let below = (at(px, py + 1) / interval).rounded(.down)
                    if band != right || band != below {
                        let isIndex = Int(max(band, right, below)) % 5 == 0
                        c = c.mixed(Colour(Palette.contour), isIndex ? 0.45 : 0.2)
                    }
                }

                if let masks {
                    if masks.forest[i] > 0 { c = c.mixed(Colour(Palette.forest), 0.4) }
                    if masks.water[i] > 0 { c = Colour(Palette.water) }
                }

                // Fog: far from the hiker and the track, desaturate toward the fog colour and darken.
                let v = Double(vis[i])
                let grey = (c.r + c.g + c.b) / 3
                let faded = c.mixed(Colour(grey, grey, grey), 0.45).mixed(Colour(Palette.fog), 0.3)
                c = faded.mixed(c, v).scaled(0.72 + 0.28 * v)

                out[i * 4] = UInt8(clamping: Int(c.r.rounded()))
                out[i * 4 + 1] = UInt8(clamping: Int(c.g.rounded()))
                out[i * 4 + 2] = UInt8(clamping: Int(c.b.rounded()))
            }
        }

        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Height ramp colour for a height normalized to 0...1 over the downloaded area.
    static func ramp(_ t: Double) -> Colour {
        let t = min(1, max(0, t))
        let stops = Palette.heightRamp
        for k in 1..<stops.count where t <= stops[k].0 {
            let (t0, c0) = stops[k - 1], (t1, c1) = stops[k]
            return Colour(c0).mixed(Colour(c1), (t - t0) / (t1 - t0))
        }
        return Colour(stops[stops.count - 1].1)
    }

    /// An RGB colour in 0...255 floating point, for blending.
    struct Colour: Equatable {
        var r, g, b: Double
        init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        init(_ c: RGBA) { self.init(Double(c.r), Double(c.g), Double(c.b)) }
        func mixed(_ o: Colour, _ t: Double) -> Colour {
            Colour(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t)
        }
        func scaled(_ k: Double) -> Colour { Colour(r * k, g * k, b * k) }
    }

    // MARK: - Fog of war

    /// Terrain pixels over which the light falls off (to 1/e) around the hiker and along the track.
    static let hikerRevealRadius = 45.0
    static let trackRevealRadius = 14.0

    /// How much of each pixel is revealed (0 = fog, 1 = fully visible).
    /// Bright around the hiker, a little dimmer along the walked track, fog elsewhere.
    static func visibility(points: [TrackPoint], hiker: MeterPoint?, viewport vp: MapViewport, everywhere: Bool = false) -> [Float] {
        let w = vp.width, h = vp.height
        var vis = [Float](repeating: everywhere ? 1 : 0, count: w * h)
        guard !everywhere else { return vis }
        // Fixed on screen, like the breadcrumbs, so the fog reads the same at every zoom.
        let trackRadius = Self.trackRevealRadius
        let hikerRadius = Self.hikerRevealRadius

        func stamp(_ c: CGPoint, radius: Double, strength: Float) {
            let reach = radius * 2.5
            guard c.x > -reach, c.y > -reach, c.x < Double(w) + reach, c.y < Double(h) + reach else { return }
            let x0 = max(0, Int(c.x - reach)), x1 = min(w - 1, Int(c.x + reach))
            let y0 = max(0, Int(c.y - reach)), y1 = min(h - 1, Int(c.y + reach))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 {
                for x in x0...x1 {
                    let d = hypot(Double(x) + 0.5 - c.x, Double(y) + 0.5 - c.y)
                    guard d < reach else { continue }
                    let v = strength * Float(exp(-d / radius))
                    let i = y * w + x
                    if v > vis[i] { vis[i] = v }
                }
            }
        }

        for (prev, next) in zip(points, points.dropFirst()) where next.source != .corrected {
            let a = vp.screenPixel(prev.position), b = vp.screenPixel(next.position)
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = max(1, Int(length / (trackRadius / 2)))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                stamp(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), radius: trackRadius, strength: 0.85)
            }
        }
        if points.count == 1, let only = points.first {
            stamp(vp.screenPixel(only.position), radius: trackRadius, strength: 0.85)
        }
        if let hiker {
            stamp(vp.screenPixel(hiker), radius: hikerRadius, strength: 1)
        }
        return vis
    }

    // MARK: - Area masks

    private static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        ctx?.setShouldAntialias(false)
        ctx?.setFillColor(gray: 1, alpha: 1)
        return ctx
    }

    /// Copies a context's pixels out in top-row-first order (CoreGraphics keeps the top row first in memory).
    private static func bytes(_ ctx: CGContext) -> [UInt8] {
        guard let data = ctx.data else { return [] }
        let src = data.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: ctx.width * ctx.height)
        for row in 0..<ctx.height {
            for col in 0..<ctx.width {
                out[row * ctx.width + col] = src[row * ctx.bytesPerRow + col]
            }
        }
        return out
    }

    private static func visible(_ f: OfflineMap.Feature, _ vp: MapViewport) -> Bool {
        let b = vp.visibleBounds
        return Double(f.maxX) >= b.minX && Double(f.minX) <= b.maxX && Double(f.maxY) >= b.minY && Double(f.minY) <= b.maxY
    }

    private static func areaMasks(_ map: OfflineMap, _ vp: MapViewport) -> (forest: [UInt8], water: [UInt8]) {
        guard let forest = grayContext(vp.width, vp.height), let water = grayContext(vp.width, vp.height) else {
            return ([UInt8](repeating: 0, count: vp.width * vp.height), [UInt8](repeating: 0, count: vp.width * vp.height))
        }
        for f in map.features where f.kind.isArea && visible(f, vp) {
            let ctx = f.kind == .forest ? forest : water
            let path = CGMutablePath()
            var first = true
            for i in 0..<(f.coords.count / 2) {
                let p = vp.bitmapPoint(MeterPoint(x: Double(f.coords[2 * i]), y: Double(f.coords[2 * i + 1])))
                if first { path.move(to: p); first = false } else { path.addLine(to: p) }
            }
            path.closeSubpath()
            ctx.addPath(path)
            ctx.fillPath()
        }
        return (bytes(forest), bytes(water))
    }

    // MARK: - Vector lines

    struct Lines {
        var streams = Path(), rivers = Path(), minorRoads = Path(), majorRoads = Path()
        var tracks = Path(), trails = Path()
        var peaks: [CGPoint] = []
    }

    /// Line features in screen points, culled to the viewport and with points closer than
    /// ~1.5 pt merged (the main cost when zoomed out).
    static func lines(map: OfflineMap, viewport vp: MapViewport) -> Lines {
        var out = Lines()
        let farOut = vp.metersPerPixel > 30
        for f in map.features where !f.kind.isArea && visible(f, vp) {
            if farOut && f.kind == .stream { continue }
            var path = Path()
            var last: CGPoint?
            let count = f.coords.count / 2
            for i in 0..<count {
                let p = vp.screenPoint(MeterPoint(x: Double(f.coords[2 * i]), y: Double(f.coords[2 * i + 1])))
                if let l = last {
                    if i != count - 1, abs(p.x - l.x) < 1.5, abs(p.y - l.y) < 1.5 { continue }
                    path.addLine(to: p)
                } else {
                    path.move(to: p)
                }
                last = p
            }
            switch f.kind {
            case .stream: out.streams.addPath(path)
            case .river: out.rivers.addPath(path)
            case .minorRoad: out.minorRoads.addPath(path)
            case .majorRoad: out.majorRoads.addPath(path)
            case .track: out.tracks.addPath(path)
            case .trail: out.trails.addPath(path)
            case .forest, .water: break
            }
        }
        let size = CGSize(width: CGFloat(vp.width) * pointsPerPixel, height: CGFloat(vp.height) * pointsPerPixel)
        for peak in map.peaks {
            let p = vp.screenPoint(MeterPoint(x: Double(peak.x), y: Double(peak.y)))
            if p.x > -8, p.y > -8, p.x < size.width + 8, p.y < size.height + 8 { out.peaks.append(p) }
        }
        return out
    }

    /// Draws lines, peaks and the breadcrumb trail into a SwiftUI canvas.
    static func drawOverlay(_ ctx: inout GraphicsContext, lines: Lines?, hike: HikeSession?, viewport vp: MapViewport) {
        let round = StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
        func stroke(_ path: Path, _ colour: RGBA, _ width: CGFloat, dash: [CGFloat] = [], halo: Bool = false) {
            guard !path.isEmpty else { return }
            if halo {
                var s = round; s.lineWidth = width + 2.5
                ctx.stroke(path, with: .color(Palette.lineHalo.color), style: s)
            }
            var s = round; s.lineWidth = width; s.dash = dash
            if !dash.isEmpty { s.lineCap = .butt }
            ctx.stroke(path, with: .color(colour.color), style: s)
        }

        if let lines {
            stroke(lines.streams, Palette.river, 1)
            stroke(lines.rivers, Palette.river, 2.2)
            stroke(lines.minorRoads, Palette.road, 1.2, halo: true)
            stroke(lines.majorRoads, Palette.road, 2.2, halo: true)
            stroke(lines.tracks, Palette.trail, 1.4, dash: [8, 4], halo: true)
            stroke(lines.trails, Palette.trail, 1.6, dash: [5, 3.5], halo: true)
            for p in lines.peaks {
                var tri = Path()
                tri.move(to: CGPoint(x: p.x, y: p.y - 5))
                tri.addLine(to: CGPoint(x: p.x + 4.5, y: p.y + 3))
                tri.addLine(to: CGPoint(x: p.x - 4.5, y: p.y + 3))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(Palette.trail.color))
                ctx.stroke(tri, with: .color(Palette.lineHalo.color), lineWidth: 1)
            }
        }

        guard let hike else { return }
        let ppp = pointsPerPixel
        for crumb in breadcrumbs(for: hike.points, in: vp) {
            let c = CGPoint(x: (CGFloat(crumb.x) + 0.5) * ppp, y: (CGFloat(vp.height - crumb.y) - 0.5) * ppp)
            let dot = Path(ellipseIn: CGRect(x: c.x - 2.4, y: c.y - 2.4, width: 4.8, height: 4.8))
            if crumb.estimated {
                // Hollow crumb: this stretch is a guess along the last heading.
                ctx.stroke(dot, with: .color(Palette.accent.color), lineWidth: 1.2)
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.4, y: c.y - 3.4, width: 6.8, height: 6.8)), with: .color(Palette.lineHalo.color))
                ctx.fill(dot, with: .color(Palette.accent.color))
            }
        }
        if let first = hike.points.first {
            let s = vp.screenPoint(first.position)
            let box = Path(CGRect(x: s.x - 5, y: s.y - 5, width: 10, height: 10))
            ctx.stroke(box, with: .color(Palette.lineHalo.color), lineWidth: 3.5)
            ctx.stroke(box, with: .color(Palette.accent.color), lineWidth: 1.6)
        }
    }

    // MARK: - Breadcrumbs

    struct Breadcrumb: Equatable {
        /// Bitmap pixel (CoreGraphics orientation) of the crumb.
        var x: Int
        var y: Int
        /// Placed from steps counted while the app was asleep.
        var estimated: Bool
    }

    /// Terrain pixels between crumbs. Fixed on screen so the trail reads the same at every zoom.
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
}
