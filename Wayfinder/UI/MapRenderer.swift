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

    /// Centre of screen pixel (px, py), top-left origin, in local meters.
    func meters(px: Int, py: Int) -> MeterPoint {
        MeterPoint(
            x: center.x + (Double(px) + 0.5 - Double(width) / 2) * metersPerPixel,
            y: center.y - (Double(py) + 0.5 - Double(height) / 2) * metersPerPixel
        )
    }

    /// World-anchored index of the top-left pixel. Dither thresholds and textures are keyed
    /// to it so they stay put on the ground instead of crawling while the map pans.
    var anchor: (x: Int, y: Int) {
        (Int((center.x / metersPerPixel).rounded()) - width / 2,
         Int((-center.y / metersPerPixel).rounded()) - height / 2)
    }

    /// Visible area in meters, with a margin so lines entering from off-screen still draw.
    var visibleBounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let hw = Double(width) / 2 * metersPerPixel + 4 * metersPerPixel
        let hh = Double(height) / 2 * metersPerPixel + 4 * metersPerPixel
        return (center.x - hw, center.y - hh, center.x + hw, center.y + hh)
    }
}

/// Draws the "fog of war" map: dithered relief terrain that is only revealed
/// around the hiker and along where they've walked, with trails, water and the
/// breadcrumb trail on top. Output is a pure black-and-white bitmap at art-pixel
/// resolution, which `PixelImage` scales up with hard edges.
enum MapRenderer {
    /// A round distance that spans ~25+ art pixels; used for the scale label.
    static func gridSpacing(metersPerPixel: Double) -> Double {
        let steps: [Double] = [50, 100, 250, 500, 1_000, 2_500, 5_000, 10_000]
        return steps.first { $0 / metersPerPixel >= 25 } ?? 20_000
    }

    /// Contour spacing for the zoom level; every 5th line is an index contour, drawn brighter.
    static func contourInterval(metersPerPixel: Double) -> Double {
        switch metersPerPixel {
        case ..<3: 10
        case ..<8: 20
        case ..<20: 50
        case ..<50: 100
        default: 200
        }
    }

    static func render(map: OfflineMap?, elevation: ElevationGrid?, hike: HikeSession?, viewport vp: MapViewport) -> CGImage? {
        let w = vp.width, h = vp.height
        guard w > 0, h > 0 else { return nil }
        let anchor = vp.anchor
        let vis = visibility(points: hike?.points ?? [], hiker: hike?.position, viewport: vp, everywhere: hike == nil)
        let masks = map.map { areaMasks($0, vp) }
        let lines = map.map { lineMasks($0, vp) }
        let heights = elevation.map { grid in
            (0..<(w * h)).map { i in grid.height(at: vp.meters(px: i % w, py: i / w)) ?? .nan }
        }
        let mpp = vp.metersPerPixel
        let interval = contourInterval(metersPerPixel: mpp)
        // Light from the north-west, the cartographic convention, so hills read as raised.
        let sun = (x: -0.6, y: 0.6, z: 0.53)

        var out = [UInt8](repeating: 0, count: w * h)
        for py in 0..<h {
            for px in 0..<w {
                let i = py * w + px
                let gx = anchor.x + px, gy = anchor.y + py
                // Sharpen the edge of the light so the fog is properly black, not a faint speckle.
                let light = Double(max(0, (vis[i] - 0.15) / 0.85))
                var tone = 0.33
                var ghost = false

                if let heights, !heights[i].isNaN {
                    let hc = heights[i]
                    func at(_ x: Int, _ y: Int) -> Double {
                        let v = heights[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)]
                        return v.isNaN ? hc : v
                    }
                    let dzdx = (at(px + 1, py) - at(px - 1, py)) / (2 * mpp)
                    let dzdn = (at(px, py - 1) - at(px, py + 1)) / (2 * mpp)
                    let k = 4.0 // vertical exaggeration, so gentle slopes still read
                    let n = (x: -dzdx * k, y: -dzdn * k, z: 1.0)
                    let shade = max(0, (n.x * sun.x + n.y * sun.y + n.z * sun.z) / sqrt(n.x * n.x + n.y * n.y + 1))
                    // Flat ground scores ~0.53; spread the difference so slopes facing the light
                    // stand out from those facing away.
                    tone = min(0.85, max(0.02, 0.26 + (shade - 0.53) * 1.4))

                    let band = (hc / interval).rounded(.down)
                    let right = (at(px + 1, py) / interval).rounded(.down)
                    let below = (at(px, py + 1) / interval).rounded(.down)
                    if band != right || band != below {
                        let isIndex = Int(max(band, right, below)) % 5 == 0
                        tone = max(tone, isIndex ? 1.0 : 0.7)
                        // Index contours stay faintly visible in the fog, so the land's shape reads ahead.
                        ghost = isIndex && ((gx + gy) % 4 + 4) % 4 == 0
                    }
                }

                if let masks {
                    if masks.forest[i] > 0 {
                        tone *= 0.62
                        if hash(gx, gy) > 0.9 { tone += 0.35 }
                    }
                    if masks.water[i] > 0 {
                        tone = ((gy % 3) + 3) % 3 == 0 ? 0.6 : 0.03
                    }
                }

                out[i] = Dither.on(tone * light, gx, gy) || (ghost && light < 0.3) ? 255 : 0
            }
        }

        if let lines {
            for i in 0..<(w * h) {
                let revealed = vis[i] > 0.25
                if lines.line[i] > 0 {
                    // Out in the fog, trails, rivers and main roads stay visible as sparse dots.
                    let gx = anchor.x + i % w, gy = anchor.y + i / w
                    if revealed || (lines.line[i] == 255 && ((gx + gy) % 3 + 3) % 3 == 0) { out[i] = 255 }
                } else if lines.halo[i] > 0 && revealed {
                    out[i] = 0
                }
            }
        }

        if let hike { drawTrack(&out, hike, vp) }

        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    // MARK: - Fog of war

    /// Art pixels over which the light falls off (to 1/e) around the hiker and along the track.
    static let hikerRevealRadius = 30.0
    static let trackRevealRadius = 9.0

    /// How much of each pixel is revealed (0 = black fog, 1 = fully visible).
    /// Bright around the hiker, dimmer along the walked track, nothing elsewhere.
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
                stamp(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), radius: trackRadius, strength: 0.8)
            }
        }
        if points.count == 1, let only = points.first {
            stamp(vp.screenPixel(only.position), radius: trackRadius, strength: 0.8)
        }
        if let hiker {
            stamp(vp.screenPixel(hiker), radius: hikerRadius, strength: 1)
        }
        return vis
    }

    // MARK: - Map features

    private static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        ctx?.setShouldAntialias(false)
        ctx?.setAllowsAntialiasing(false)
        ctx?.setLineCap(.square)
        ctx?.setFillColor(gray: 1, alpha: 1)
        ctx?.setStrokeColor(gray: 1, alpha: 1)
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
            ctx.addPath(makePath(f.coords, vp, closed: true))
            ctx.fillPath()
        }
        return (bytes(forest), bytes(water))
    }

    private static func lineMasks(_ map: OfflineMap, _ vp: MapViewport) -> (line: [UInt8], halo: [UInt8]) {
        guard let line = grayContext(vp.width, vp.height), let halo = grayContext(vp.width, vp.height) else {
            return ([UInt8](repeating: 0, count: vp.width * vp.height), [UInt8](repeating: 0, count: vp.width * vp.height))
        }
        let farOut = vp.metersPerPixel > 30
        for f in map.features where !f.kind.isArea && visible(f, vp) {
            if farOut && f.kind == .stream { continue }
            let (width, dash): (CGFloat, [CGFloat]) = switch f.kind {
            case .river, .majorRoad: (2, [])
            case .stream, .minorRoad: (1, [])
            case .track: (1, [3, 1])
            case .trail: (1, [2, 2])
            case .forest, .water: (1, [])
            }
            // 255 = also drawn faintly in the fog; 128 = only where revealed.
            let ghost: CGFloat = [.trail, .river, .majorRoad].contains(f.kind) ? 1 : 0.5
            let path = makePath(f.coords, vp, closed: false)
            halo.addPath(path)
            halo.setLineWidth(width + 2)
            halo.setLineDash(phase: 0, lengths: [])
            halo.strokePath()
            line.setStrokeColor(gray: ghost, alpha: 1)
            line.addPath(path)
            line.setLineWidth(width)
            line.setLineDash(phase: 0, lengths: dash)
            line.strokePath()
        }
        for peak in map.peaks {
            let p = vp.bitmapPoint(MeterPoint(x: Double(peak.x), y: Double(peak.y)))
            let x = p.x.rounded(.down), y = p.y.rounded(.down)
            guard x >= -3, y >= -3, x <= Double(vp.width) + 3, y <= Double(vp.height) + 3 else { continue }
            halo.fill(CGRect(x: x - 3, y: y - 2, width: 7, height: 5))
            line.setFillColor(gray: 1, alpha: 1)
            line.fill(CGRect(x: x - 2, y: y - 1, width: 5, height: 1))
            line.fill(CGRect(x: x - 1, y: y, width: 3, height: 1))
            line.fill(CGRect(x: x, y: y + 1, width: 1, height: 1))
        }
        return (bytes(line), bytes(halo))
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

    /// Cheap stable per-pixel noise in 0...1, for forest speckle.
    private static func hash(_ x: Int, _ y: Int) -> Double {
        var n = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663)
        n ^= n >> 13
        n &*= 0x5BD1_E995
        n ^= n >> 15
        return Double(n & 0xFFFF) / 65_535
    }

    // MARK: - Breadcrumbs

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

    private static func drawTrack(_ out: inout [UInt8], _ hike: HikeSession, _ vp: MapViewport) {
        let w = vp.width, h = vp.height
        func set(_ x: Int, _ y: Int, _ v: UInt8) {
            if x >= 0, y >= 0, x < w, y < h { out[y * w + x] = v }
        }

        for crumb in breadcrumbs(for: hike.points, in: vp) {
            // Convert the crumb's bitmap corner to its top-left screen pixel.
            let sx = crumb.x, sy = h - 2 - crumb.y
            guard sx > -4, sy > -4, sx < w + 4, sy < h + 4 else { continue }
            for dy in -1...2 { for dx in -1...2 { set(sx + dx, sy + dy, 0) } }
            if crumb.estimated {
                // Half-lit crumb: this stretch is a guess along the last heading.
                set(sx, sy, 255)
                set(sx + 1, sy + 1, 255)
            } else {
                for dy in 0...1 { for dx in 0...1 { set(sx + dx, sy + dy, 255) } }
            }
        }

        // Start marker: hollow white square.
        if let first = hike.points.first {
            let s = vp.screenPixel(first.position)
            let x = Int(s.x.rounded(.down)), y = Int(s.y.rounded(.down))
            for dy in -3...3 { for dx in -3...3 { set(x + dx, y + dy, 0) } }
            for dy in -2...2 { for dx in -2...2 where abs(dx) == 2 || abs(dy) == 2 { set(x + dx, y + dy, 255) } }
            set(x, y, 255)
        }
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
