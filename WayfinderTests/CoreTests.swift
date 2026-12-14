import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Wayfinder

struct SolarCalculatorTests {
    private func date(_ y: Int, _ m: Int, _ d: Int, tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 9))!
    }

    private func minutesOfDay(_ date: Date, tz: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute], from: date)
        return c.hour! * 60 + c.minute!
    }

    @Test func denverSummerSolstice() throws {
        // Published (timeanddate / NOAA): sunrise 5:32, sunset 20:31 MDT.
        let tz = TimeZone(identifier: "America/Denver")!
        let sun = SolarCalculator.sunTimes(on: date(2024, 6, 20, tz: tz), latitude: 39.7392, longitude: -104.9903, timeZone: tz)
        #expect(sun.kind == .normal)
        let rise = try #require(sun.sunrise), set = try #require(sun.sunset)
        #expect(abs(minutesOfDay(rise, tz: tz) - (5 * 60 + 32)) <= 3)
        #expect(abs(minutesOfDay(set, tz: tz) - (20 * 60 + 31)) <= 3)
    }

    @Test func sydneyWinterStaysOnRequestedDay() throws {
        // East longitude, southern hemisphere. Published: sunrise 7:00, sunset 16:54 AEST.
        let tz = TimeZone(identifier: "Australia/Sydney")!
        let day = date(2024, 6, 21, tz: tz)
        let sun = SolarCalculator.sunTimes(on: day, latitude: -33.8688, longitude: 151.2093, timeZone: tz)
        let rise = try #require(sun.sunrise), set = try #require(sun.sunset)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        #expect(cal.isDate(rise, inSameDayAs: day))
        #expect(abs(minutesOfDay(rise, tz: tz) - (7 * 60)) <= 3)
        #expect(abs(minutesOfDay(set, tz: tz) - (16 * 60 + 54)) <= 3)
    }

    @Test func polarDayAndNight() {
        let tz = TimeZone(identifier: "Europe/Oslo")!
        let summer = SolarCalculator.sunTimes(on: date(2024, 6, 21, tz: tz), latitude: 69.65, longitude: 18.96, timeZone: tz)
        let winter = SolarCalculator.sunTimes(on: date(2024, 12, 21, tz: tz), latitude: 69.65, longitude: 18.96, timeZone: tz)
        #expect(summer.kind == .polarDay)
        #expect(winter.kind == .polarNight)
    }
}

struct DeadReckoningTests {
    @Test func advancesAlongCompassBearings() {
        let north = DeadReckoning.advance(.zero, distance: 10, trueHeading: 0)
        let east = DeadReckoning.advance(.zero, distance: 10, trueHeading: 90)
        let southWest = DeadReckoning.advance(.zero, distance: 10, trueHeading: 225)
        #expect(abs(north.x) < 1e-9 && abs(north.y - 10) < 1e-9)
        #expect(abs(east.x - 10) < 1e-9 && abs(east.y) < 1e-9)
        #expect(southWest.x < 0 && southWest.y < 0 && abs(southWest.distance(to: .zero) - 10) < 1e-9)
    }

    @Test func headingAveragerHandlesWrapAround() throws {
        var avg = HeadingAverager()
        avg.add(350)
        avg.add(10)
        let mean = try #require(avg.mean)
        #expect(min(mean, 360 - mean) < 1e-6)
    }

    @Test func consumeFallsBackAndResets() {
        var avg = HeadingAverager()
        #expect(avg.consume(fallback: 42) == 42)
        avg.add(90)
        #expect(avg.consume(fallback: 42).map { abs($0 - 90) < 1e-9 } == true)
        #expect(avg.count == 0)
    }

    @Test func bearingHelpers() {
        #expect(Bearing.normalized(-10) == 350)
        #expect(Bearing.signed(350) == -10)
        #expect(Bearing.compassPoint(44) == "NE")
        #expect(Bearing.compassPoint(359) == "N")
    }
}

struct ProjectionTests {
    @Test func roundTripsAndScales() {
        let proj = LocalProjection(origin: GeoPoint(latitude: 46.85, longitude: -121.76))
        let p = GeoPoint(latitude: 46.95, longitude: -121.66)
        let m = proj.toMeters(p)
        let back = proj.toGeo(m)
        #expect(abs(back.latitude - p.latitude) < 1e-9 && abs(back.longitude - p.longitude) < 1e-9)
        // 0.1° of latitude ≈ 11.1 km.
        #expect(abs(m.y - 11_119) < 20)
    }
}

struct OfflineMapTests {
    @Test func parsesOverpassResponse() throws {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"highway":"path"},
           "geometry":[{"lat":46.85,"lon":-121.76},{"lat":46.851,"lon":-121.76},null]},
          {"type":"way","id":2,"tags":{"highway":"service"},
           "geometry":[{"lat":46.85,"lon":-121.76},{"lat":46.86,"lon":-121.76}]},
          {"type":"relation","id":3,"tags":{"natural":"water","type":"multipolygon"},"members":[
            {"type":"way","ref":9,"role":"outer","geometry":[{"lat":46.84,"lon":-121.75},{"lat":46.841,"lon":-121.75},{"lat":46.841,"lon":-121.751}]},
            {"type":"way","ref":10,"role":"inner","geometry":[{"lat":46.84,"lon":-121.75},{"lat":46.8405,"lon":-121.75},{"lat":46.8405,"lon":-121.7505}]}
          ]},
          {"type":"node","id":4,"lat":46.8529,"lon":-121.7604,"tags":{"natural":"peak","name":"Mount Rainier","ele":"4392"}}
        ]}
        """
        let response = try JSONDecoder().decode(OverpassResponse.self, from: Data(json.utf8))
        let map = OfflineMap(overpass: response, origin: GeoPoint(latitude: 46.85, longitude: -121.76), radius: 1_000)

        #expect(map.features.map(\.kind) == [.water, .trail]) // areas sorted first; service road ignored; inner ring skipped
        let trail = try #require(map.features.last)
        #expect(trail.coords == [0, 0, 0, 111])
        #expect(map.peaks.first?.name == "Mount Rainier")
    }

    @Test func classifiesTags() {
        #expect(OfflineMap.classify(["highway": "primary_link"]) == .majorRoad)
        #expect(OfflineMap.classify(["highway": "track"]) == .track)
        #expect(OfflineMap.classify(["waterway": "stream"]) == .stream)
        #expect(OfflineMap.classify(["natural": "wood"]) == .forest)
        #expect(OfflineMap.classify(["building": "yes"]) == nil)
    }
}

struct BreadcrumbTests {
    private let viewport = MapViewport(center: .zero, metersPerPixel: 1, width: 200, height: 200)

    private func point(_ x: Double, _ y: Double, _ source: TrackPoint.Source = .walked) -> TrackPoint {
        TrackPoint(position: MeterPoint(x: x, y: y), time: Date(), source: source)
    }

    @Test func crumbsAreEvenlySpacedAcrossSegments() {
        // 50 px east in three uneven segments → a crumb every 5 px, carried across segment joins.
        let track = [point(0, 0, .start), point(7, 0), point(23, 0), point(50, 0)]
        let xs = MapRenderer.breadcrumbs(for: track, in: viewport).map(\.x)
        #expect(xs == Array(stride(from: 105, through: 150, by: 5)))
    }

    @Test func noCrumbsAcrossACorrection() {
        let track = [point(0, 0, .start), point(10, 0), point(60, 0, .corrected), point(70, 0)]
        let xs = MapRenderer.breadcrumbs(for: track, in: viewport).map(\.x)
        let bridged = xs.filter { $0 > 110 && $0 < 160 }
        let afterJump = xs.filter { $0 >= 160 }
        #expect(bridged.isEmpty)
        #expect(!afterJump.isEmpty)
    }

    @Test func estimatedStretchIsMarkedAndSparser() {
        let track = [point(0, 0, .start), point(0, 40, .estimated)]
        let crumbs = MapRenderer.breadcrumbs(for: track, in: viewport)
        let walkedCrumbs = crumbs.filter { !$0.estimated }
        #expect(walkedCrumbs.isEmpty)
        #expect(crumbs.count == Int(40 / MapRenderer.estimatedCrumbSpacing))
    }
}

struct OverpassQueryTests {
    @Test func waysUseLeanOutputButRelationsKeepMembers() {
        let q = OverpassQuery.make(south: 1, west: 2, north: 3, east: 4)
        #expect(q.contains(".features out tags geom qt;"))
        #expect(q.contains(".areas out geom qt;")) // relation outer rings need member geometry
        #expect(q.contains("[bbox:1.00000,2.00000,3.00000,4.00000]"))
    }
}

struct ElevationTests {
    @Test func terrariumHeightDecoding() {
        // 0 m is (128, 0, 0); Rainier's summit area ~4392 m is (145, 40, 0).
        #expect(TerrainTiles.height(r: 128, g: 0, b: 0) == 0)
        #expect(TerrainTiles.height(r: 145, g: 40, b: 0) == 4_392)
        #expect(TerrainTiles.height(r: 127, g: 246, b: 0) == -10)
    }

    @Test func decodesPNGWithoutColourShift() throws {
        // A synthetic Terrarium tile: height rises 1 m per column from 1000 m.
        let size = TerrainTiles.tileSize
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let v = 32_768 + 1_000 + x
                let i = (y * size + x) * 4
                bytes[i] = UInt8(v >> 8); bytes[i + 1] = UInt8(v & 255); bytes[i + 2] = 0
            }
        }
        let image = try #require(CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))

        let heights = try #require(TerrainTiles.decode(png: data as Data))
        #expect(heights[0] == 1_000)
        #expect(heights[255] == 1_255)
        #expect(heights[100 * size + 17] == 1_017)
    }

    @Test func tilesCoverTheRadius() {
        let tiles = TerrainTiles.tiles(around: GeoPoint(latitude: 46.85, longitude: -121.76), radius: 24_140)
        #expect(tiles.count >= 9 && tiles.count <= 25)
        // Rainier's summit tile at z11 (checked against the live server).
        #expect(tiles.contains(TerrainTiles.Tile(z: 11, x: 331, y: 721)))
    }

    @Test func assembleAndInterpolate() throws {
        let origin = GeoPoint(latitude: 46.85, longitude: -121.76)
        let radius = 2_000.0
        // Flat ground at 500 m across every tile.
        var decoded: [TerrainTiles.Tile: [Float]] = [:]
        for tile in TerrainTiles.tiles(around: origin, radius: radius) {
            decoded[tile] = [Float](repeating: 500, count: 256 * 256)
        }
        let grid = TerrainTiles.assemble(origin: origin, radius: radius, tiles: decoded)
        #expect(grid.size == 81)
        #expect(grid.height(at: .zero) == 500)
        #expect(grid.height(at: MeterPoint(x: 1_999, y: -1_999)) == 500)
        #expect(grid.height(at: MeterPoint(x: 2_100, y: 0)) == nil)

        // Round trip through the file format.
        let copy = try #require(ElevationGrid(encoded: grid.encoded()))
        #expect(copy.heights == grid.heights)
        #expect(copy.origin == grid.origin && copy.spacing == grid.spacing)
    }

    @Test func bilinearBetweenSamples() {
        let grid = ElevationGrid(origin: GeoPoint(latitude: 0, longitude: 0), spacing: 10, size: 3, heights: [
            0, 10, 20,
            0, 10, 20,
            100, 110, 120,
        ])
        #expect(grid.height(at: MeterPoint(x: -5, y: -10)) == 5)
        #expect(grid.height(at: MeterPoint(x: 0, y: 5)) == 60)
    }
}

struct FogTests {
    @Test func revealedNearHikerAndTrackOnly() {
        let vp = MapViewport(center: .zero, metersPerPixel: 10, width: 200, height: 200)
        let points = [
            TrackPoint(position: .zero, time: Date(), source: .start),
            TrackPoint(position: MeterPoint(x: 500, y: 0), time: Date(), source: .walked),
        ]
        let vis = MapRenderer.visibility(points: points, hiker: MeterPoint(x: 500, y: 0), viewport: vp)
        func at(_ m: MeterPoint) -> Float {
            let p = vp.screenPixel(m)
            return vis[Int(p.y) * vp.width + Int(p.x)]
        }
        #expect(at(MeterPoint(x: 500, y: 0)) > 0.9)  // hiker
        #expect(at(MeterPoint(x: 250, y: 0)) > 0.6)  // on the track
        #expect(at(MeterPoint(x: -800, y: 900)) == 0) // far from the hiker and the track: fog
    }
}

struct CompassAnglesTests {
    @Test func needleTurnsWithThePhoneButRingNorthStays() {
        // Declination 15° E: magnetic north is 15° clockwise from up on the north-up map.
        let facingNorth = CompassAngles.onMap(magneticHeading: 0, declination: 15, tracking: true)
        let facingEast = CompassAngles.onMap(magneticHeading: 90, declination: 15, tracking: true)
        #expect(facingNorth.needle == 0)
        #expect(facingEast.needle == -90) // real north is to your left when you face east
        #expect(facingNorth.north == 15 && facingEast.north == 15)
        #expect(facingEast.travel == 105) // facing direction on the map uses true heading
    }

    @Test func noCompassOrNotTracking() {
        let none = CompassAngles.onMap(magneticHeading: nil, declination: 15, tracking: true)
        #expect(none.needle == 15 && none.travel == nil)
        #expect(CompassAngles.onMap(magneticHeading: 40, declination: 0, tracking: false).travel == nil)
    }

    @Test func standaloneRingTurnsWithNeedle() {
        let a = CompassAngles.standalone(magneticHeading: 30)
        #expect(a.needle == -30 && a.north == -30 && a.travel == 0)
    }
}

struct ReliefTests {
    @Test func rampRunsBlueToSand() {
        let low = MapRenderer.ramp(0), high = MapRenderer.ramp(1)
        #expect(low.b > low.r)   // valleys are blue
        #expect(high.r > high.b) // summits are warm
        #expect(MapRenderer.ramp(-1) == low && MapRenderer.ramp(2) == high)
    }

    @Test func elevationRangeIgnoresOutliers() {
        var heights = [Int16](repeating: 1_000, count: 10_000)
        for i in 0..<5_000 { heights[i] = 2_000 }
        heights[0] = -500 // a bad sample
        heights[1] = 9_000
        let grid = ElevationGrid(origin: GeoPoint(latitude: 0, longitude: 0), spacing: 50, size: 100, heights: heights)
        #expect(grid.low == 1_000 && grid.high == 2_000)
    }
}
