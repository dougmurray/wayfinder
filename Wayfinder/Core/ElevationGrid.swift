import CoreGraphics
import Foundation
import ImageIO

/// Terrain heights around the Start point, on a square grid in the same local
/// meters as the map and track. Built once from terrain tiles at Start.
struct ElevationGrid: Sendable {
    var origin: GeoPoint
    /// Meters between grid samples.
    var spacing: Double
    /// Samples per side; the grid is centred on `origin`.
    var size: Int
    /// Row-major heights in whole meters. Row 0 is the southern edge, column 0 the western edge.
    var heights: [Int16]
    /// Low and high ends of the area's heights (2nd and 98th percentile), so the map's colour
    /// ramp spans this hike's own terrain whether it's at sea level or in the Rockies.
    private(set) var low: Double = 0
    private(set) var high: Double = 1

    var halfExtent: Double { Double(size - 1) / 2 * spacing }

    /// Bilinear height at a local point, or nil outside the grid.
    func height(at p: MeterPoint) -> Double? {
        let fx = (p.x + halfExtent) / spacing
        let fy = (p.y + halfExtent) / spacing
        let last = Double(size - 1)
        guard size >= 2, fx >= 0, fy >= 0, fx <= last, fy <= last else { return nil }
        let x0 = min(Int(fx), size - 2), y0 = min(Int(fy), size - 2)
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let i = y0 * size + x0
        let a = Double(heights[i]), b = Double(heights[i + 1])
        let c = Double(heights[i + size]), d = Double(heights[i + size + 1])
        return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    }

    // MARK: - File format: "WFE1", lat, lon, spacing (Float64), size (Int32), heights (Int16), little-endian

    private static let magic = Data("WFE1".utf8)

    func encoded() -> Data {
        var data = Self.magic
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(origin.latitude.bitPattern.littleEndian)
        append(origin.longitude.bitPattern.littleEndian)
        append(spacing.bitPattern.littleEndian)
        append(Int32(size).littleEndian)
        heights.withUnsafeBufferPointer { buffer in
            for h in buffer { append(h.littleEndian) }
        }
        return data
    }

    init(origin: GeoPoint, spacing: Double, size: Int, heights: [Int16]) {
        self.origin = origin
        self.spacing = spacing
        self.size = size
        self.heights = heights
        (low, high) = Self.range(of: heights)
    }

    private static func range(of heights: [Int16]) -> (Double, Double) {
        guard !heights.isEmpty else { return (0, 1) }
        let step = max(1, heights.count / 20_000)
        let sample = stride(from: 0, to: heights.count, by: step).map { heights[$0] }.sorted()
        let lo = Double(sample[sample.count * 2 / 100])
        let hi = Double(sample[min(sample.count - 1, sample.count * 98 / 100)])
        return (lo, max(hi, lo + 1))
    }

    init?(encoded data: Data) {
        let header = 4 + 8 * 3 + 4
        guard data.count >= header, data.prefix(4) == Self.magic else { return nil }
        func read<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        let lat = Double(bitPattern: read(UInt64.self, at: 4))
        let lon = Double(bitPattern: read(UInt64.self, at: 12))
        let spacing = Double(bitPattern: read(UInt64.self, at: 20))
        let size = Int(read(Int32.self, at: 28))
        guard size > 1, spacing > 0, data.count == header + size * size * 2 else { return nil }
        var heights = [Int16](repeating: 0, count: size * size)
        for i in 0..<heights.count { heights[i] = read(Int16.self, at: header + i * 2) }
        self.init(origin: GeoPoint(latitude: lat, longitude: lon), spacing: spacing, size: size, heights: heights)
    }
}

/// Free terrain tiles (Mapzen "Terrarium" format, hosted on AWS Open Data).
/// Each 256×256 PNG encodes height in its colour: (R × 256 + G + B / 256) − 32768 meters.
enum TerrainTiles {
    /// Zoom 11: about 50 m per pixel at hiking latitudes; ~16–25 tiles (2–4 MB) for a 15-mile radius.
    static let zoom = 11
    static let tileSize = 256
    /// Spacing of the stored grid; matches the tiles' native resolution.
    static let gridSpacing = 50.0

    struct Tile: Hashable, Codable, Sendable {
        var z: Int, x: Int, y: Int
        var key: String { "\(z)-\(x)-\(y)" }
        var url: URL { URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(z)/\(x)/\(y).png")! }
    }

    /// Web Mercator position in global pixels at `zoom`.
    static func worldPixel(_ g: GeoPoint, zoom: Int) -> (x: Double, y: Double) {
        let scale = Double(tileSize) * pow(2, Double(zoom))
        let lat = g.latitude * .pi / 180
        let x = (g.longitude + 180) / 360 * scale
        let y = (1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * scale
        return (x, y)
    }

    static func tiles(around origin: GeoPoint, radius: Double, zoom: Int = zoom) -> [Tile] {
        let box = LocalProjection(origin: origin).boundingBox(radius: radius)
        let nw = worldPixel(GeoPoint(latitude: box.north, longitude: box.west), zoom: zoom)
        let se = worldPixel(GeoPoint(latitude: box.south, longitude: box.east), zoom: zoom)
        let x0 = Int(nw.x) / tileSize, x1 = Int(se.x) / tileSize
        let y0 = Int(nw.y) / tileSize, y1 = Int(se.y) / tileSize
        return (y0...y1).flatMap { y in (x0...x1).map { x in Tile(z: zoom, x: x, y: y) } }
    }

    static func height(r: UInt8, g: UInt8, b: UInt8) -> Float {
        Float(r) * 256 + Float(g) + Float(b) / 256 - 32_768
    }

    /// Decodes a Terrarium PNG into 256×256 heights (row-major, north row first).
    static func decode(png data: Data) -> [Float]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == tileSize, image.height == tileSize
        else { return nil }
        // Draw into a context in the image's own RGB colour space so no colour conversion
        // alters the encoded values.
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: tileSize * tileSize * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: tileSize, height: tileSize, bitsPerComponent: 8,
                bytesPerRow: tileSize * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: tileSize, height: tileSize))
            return true
        }
        guard drawn else { return nil }
        return (0..<(tileSize * tileSize)).map { i in height(r: bytes[i * 4], g: bytes[i * 4 + 1], b: bytes[i * 4 + 2]) }
    }

    /// Resamples decoded tiles onto a local grid centred on `origin`.
    /// Missing tiles (e.g. open ocean, or a download that never succeeded) read as 0 m.
    static func assemble(
        origin: GeoPoint, radius: Double, spacing: Double = gridSpacing, zoom: Int = zoom,
        tiles: [Tile: [Float]]
    ) -> ElevationGrid {
        let projection = LocalProjection(origin: origin)
        let size = Int((2 * radius / spacing).rounded(.up)) + 1
        let half = Double(size - 1) / 2 * spacing

        func sample(_ px: Int, _ py: Int) -> Float {
            let tile = Tile(z: zoom, x: px >> 8, y: py >> 8)
            guard let heights = tiles[tile] else { return 0 }
            return heights[(py & 255) * tileSize + (px & 255)]
        }

        var heights = [Int16](repeating: 0, count: size * size)
        for row in 0..<size {
            for col in 0..<size {
                let geo = projection.toGeo(MeterPoint(x: Double(col) * spacing - half, y: Double(row) * spacing - half))
                let w = worldPixel(geo, zoom: zoom)
                // Pixel centres sit at +0.5; bilinear between the four nearest.
                let fx = w.x - 0.5, fy = w.y - 0.5
                let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
                let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
                let top = sample(x0, y0) * (1 - tx) + sample(x0 + 1, y0) * tx
                let bottom = sample(x0, y0 + 1) * (1 - tx) + sample(x0 + 1, y0 + 1) * tx
                let h = top * (1 - ty) + bottom * ty
                heights[row * size + col] = Int16(clamping: Int(h.rounded()))
            }
        }
        return ElevationGrid(origin: origin, spacing: spacing, size: size, heights: heights)
    }
}
