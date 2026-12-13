import Foundation

/// A latitude/longitude pair in degrees.
struct GeoPoint: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double
}

/// A position in meters on a flat local grid: `x` points east, `y` points north.
struct MeterPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double

    static let zero = MeterPoint(x: 0, y: 0)

    func distance(to other: MeterPoint) -> Double {
        hypot(other.x - x, other.y - y)
    }
}

/// Equirectangular projection centred on `origin`.
///
/// Within the ~25 km a hike covers, the error is far below what step counting
/// can resolve, and it keeps all track and map math in plain meters.
struct LocalProjection: Codable, Hashable, Sendable {
    static let earthRadius = 6_371_008.8

    let origin: GeoPoint

    private var metersPerDegreeLat: Double { Self.earthRadius * .pi / 180 }
    private var metersPerDegreeLon: Double { metersPerDegreeLat * cos(origin.latitude * .pi / 180) }

    func toMeters(_ p: GeoPoint) -> MeterPoint {
        MeterPoint(
            x: (p.longitude - origin.longitude) * metersPerDegreeLon,
            y: (p.latitude - origin.latitude) * metersPerDegreeLat
        )
    }

    func toGeo(_ m: MeterPoint) -> GeoPoint {
        GeoPoint(
            latitude: origin.latitude + m.y / metersPerDegreeLat,
            longitude: origin.longitude + m.x / metersPerDegreeLon
        )
    }

    /// Bounding box (south, west, north, east) of a square of `radius` meters around the origin.
    func boundingBox(radius: Double) -> (south: Double, west: Double, north: Double, east: Double) {
        let sw = toGeo(MeterPoint(x: -radius, y: -radius))
        let ne = toGeo(MeterPoint(x: radius, y: radius))
        return (sw.latitude, sw.longitude, ne.latitude, ne.longitude)
    }
}

enum Bearing {
    /// Wraps any angle in degrees into 0..<360.
    static func normalized(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// Wraps any angle in degrees into -180..<180.
    static func signed(_ degrees: Double) -> Double {
        let n = normalized(degrees)
        return n >= 180 ? n - 360 : n
    }

    static func compassPoint(_ degrees: Double) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int((normalized(degrees) + 22.5) / 45) % 8]
    }
}
