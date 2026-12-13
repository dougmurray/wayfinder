import Foundation

/// The map downloaded at Start: OpenStreetMap features projected to local meters.
///
/// Coordinates are stored as whole meters, which is finer than the smallest
/// map pixel and keeps the file a few MB for a 15-mile radius.
struct OfflineMap: Codable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case forest, water, river, stream, majorRoad, minorRoad, track, trail

        var isArea: Bool { self == .forest || self == .water }
    }

    struct Feature: Codable, Sendable {
        var kind: Kind
        /// Interleaved x, y pairs in meters.
        var coords: [Int32]
        var minX: Int32, minY: Int32, maxX: Int32, maxY: Int32

        init?(kind: Kind, points: [MeterPoint]) {
            var coords: [Int32] = []
            coords.reserveCapacity(points.count * 2)
            for p in points {
                let x = Int32(p.x.rounded()), y = Int32(p.y.rounded())
                // Drop consecutive duplicates after rounding.
                if coords.count >= 2, coords[coords.count - 2] == x, coords[coords.count - 1] == y { continue }
                coords.append(x)
                coords.append(y)
            }
            guard coords.count >= 4 else { return nil }
            self.kind = kind
            self.coords = coords
            let xs = stride(from: 0, to: coords.count, by: 2).map { coords[$0] }
            let ys = stride(from: 1, to: coords.count, by: 2).map { coords[$0] }
            minX = xs.min()!; maxX = xs.max()!
            minY = ys.min()!; maxY = ys.max()!
        }
    }

    struct Peak: Codable, Sendable {
        var name: String?
        var elevation: String?
        var x: Int32
        var y: Int32
    }

    var origin: GeoPoint
    var radius: Double
    var downloadedAt: Date
    var features: [Feature]
    var peaks: [Peak]
}

// MARK: - OpenStreetMap / Overpass

enum OverpassQuery {
    static func make(south: Double, west: Double, north: Double, east: Double) -> String {
        let bbox = String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east)
        return """
        [out:json][timeout:120][bbox:\(bbox)];
        (
          way["highway"~"^(path|footway|bridleway|steps|track|cycleway|unclassified|residential|living_street|tertiary|tertiary_link|secondary|secondary_link|primary|primary_link|trunk|trunk_link|motorway|motorway_link)$"];
          way["waterway"~"^(river|stream|canal)$"];
          way["natural"="water"];
          way["landuse"="forest"];
          way["natural"="wood"];
          node["natural"="peak"];
        )->.features;
        (
          relation["natural"="water"];
          relation["landuse"="forest"];
          relation["natural"="wood"];
        )->.areas;
        .features out tags geom qt;
        .areas out geom qt;
        """
    }
}

struct OverpassResponse: Decodable, Sendable {
    struct LatLon: Decodable, Sendable {
        var lat: Double
        var lon: Double
    }

    struct Member: Decodable, Sendable {
        var type: String
        var role: String?
        var geometry: [LatLon?]?
    }

    struct Element: Decodable, Sendable {
        var type: String
        var lat: Double?
        var lon: Double?
        var tags: [String: String]?
        var geometry: [LatLon?]?
        var members: [Member]?
    }

    var elements: [Element]
}

extension OfflineMap {
    /// Converts an Overpass `out geom` response into an offline map.
    init(overpass: OverpassResponse, origin: GeoPoint, radius: Double, downloadedAt: Date = Date()) {
        let projection = LocalProjection(origin: origin)
        var features: [Feature] = []
        var peaks: [Peak] = []

        func project(_ geometry: [OverpassResponse.LatLon?]) -> [MeterPoint] {
            geometry.compactMap { $0 }.map { projection.toMeters(GeoPoint(latitude: $0.lat, longitude: $0.lon)) }
        }

        for element in overpass.elements {
            let tags = element.tags ?? [:]
            switch element.type {
            case "node":
                guard tags["natural"] == "peak", let lat = element.lat, let lon = element.lon else { continue }
                let p = projection.toMeters(GeoPoint(latitude: lat, longitude: lon))
                peaks.append(Peak(name: tags["name"], elevation: tags["ele"], x: Int32(p.x.rounded()), y: Int32(p.y.rounded())))

            case "way":
                guard let kind = Self.classify(tags), let geometry = element.geometry else { continue }
                if let f = Feature(kind: kind, points: project(geometry)) { features.append(f) }

            case "relation":
                // Multipolygon lakes and forests: draw each outer ring. Inner rings
                // (islands, clearings) are skipped, which is fine at pixel-art scale.
                guard let kind = Self.classify(tags), kind.isArea else { continue }
                for member in element.members ?? [] where member.type == "way" && (member.role ?? "outer") == "outer" {
                    if let geometry = member.geometry, let f = Feature(kind: kind, points: project(geometry)) {
                        features.append(f)
                    }
                }

            default:
                continue
            }
        }

        // Areas first so lines are drawn on top of them.
        let order = Dictionary(uniqueKeysWithValues: Kind.allCases.enumerated().map { ($1, $0) })
        features.sort { order[$0.kind]! < order[$1.kind]! }

        self.init(origin: origin, radius: radius, downloadedAt: downloadedAt, features: features, peaks: peaks)
    }

    static func classify(_ tags: [String: String]) -> Kind? {
        if let highway = tags["highway"] {
            switch highway {
            case "path", "footway", "bridleway", "steps", "cycleway": return .trail
            case "track": return .track
            case "unclassified", "residential", "living_street", "tertiary", "tertiary_link": return .minorRoad
            case let h where ["secondary", "primary", "trunk", "motorway"].contains(where: { h.hasPrefix($0) }): return .majorRoad
            default: return nil
            }
        }
        switch tags["waterway"] {
        case "river", "canal": return .river
        case "stream": return .stream
        default: break
        }
        if tags["natural"] == "water" { return .water }
        if tags["landuse"] == "forest" || tags["natural"] == "wood" { return .forest }
        return nil
    }
}
