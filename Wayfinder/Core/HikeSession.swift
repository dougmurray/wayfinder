import Foundation

struct TrackPoint: Codable, Hashable, Sendable {
    enum Source: String, Codable, Sendable {
        /// Where the GPS fix was taken.
        case start
        /// Live steps + compass.
        case walked
        /// Steps counted while the app was asleep, applied along the last known heading.
        case estimated
        /// The hiker moved their position by hand ("I'm here"); no line is drawn into it.
        case corrected
    }

    var position: MeterPoint
    var time: Date
    var source: Source
}

/// One hike, from Start to Stop. Persisted so a hike survives the app being killed.
struct HikeSession: Codable, Sendable {
    var id = UUID()
    var startDate: Date
    var endDate: Date?
    var origin: GeoPoint
    /// Degrees to add to a magnetic heading to get a true heading, measured at Start.
    var declination: Double
    var sun: SunTimes
    var points: [TrackPoint]
    /// Meters walked according to the pedometer (excludes manual corrections).
    var distanceWalked: Double = 0
    var steps: Int = 0
    /// End of the last pedometer interval already applied to the track.
    var lastPedometerDate: Date
    /// Last true heading used for dead reckoning; used to place steps taken while asleep.
    var lastTrueHeading: Double?
    /// Optional so hikes saved before this field existed still decode (nil = no download pending).
    var mapStatus: MapStatus?

    enum MapStatus: String, Codable, Sendable {
        /// Tracking has started; the map is still on its way.
        case downloading
        case ready
        /// Automatic retries ran out; the hiker can retry by hand.
        case failed
    }

    var isActive: Bool { endDate == nil }
    var position: MeterPoint { points.last?.position ?? .zero }
    var projection: LocalProjection { LocalProjection(origin: origin) }

    func elapsed(at now: Date) -> TimeInterval {
        (endDate ?? now).timeIntervalSince(startDate)
    }
}
