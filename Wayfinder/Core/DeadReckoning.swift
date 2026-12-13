import Foundation

/// Pedestrian dead reckoning: walked distance + heading → new position.
enum DeadReckoning {
    /// Moves `point` by `distance` meters toward `trueHeading` (degrees clockwise from true north).
    static func advance(_ point: MeterPoint, distance: Double, trueHeading: Double) -> MeterPoint {
        let r = trueHeading * .pi / 180
        return MeterPoint(x: point.x + distance * sin(r), y: point.y + distance * cos(r))
    }

    /// Used only when the device reports steps but not distance.
    static let fallbackStrideMeters = 0.76
}

/// Averages compass headings between pedometer updates.
///
/// Pedometer updates arrive every few seconds and cover several steps, so we
/// apply the *mean* heading over that window rather than whatever the compass
/// says at the moment the update lands. Uses a circular mean so 359° and 1°
/// average to 0°, not 180°.
struct HeadingAverager: Sendable {
    private var sumSin = 0.0
    private var sumCos = 0.0
    private(set) var count = 0

    mutating func add(_ degrees: Double) {
        let r = degrees * .pi / 180
        sumSin += sin(r)
        sumCos += cos(r)
        count += 1
    }

    var mean: Double? {
        guard count > 0, hypot(sumSin, sumCos) > 1e-9 else { return nil }
        return Bearing.normalized(atan2(sumSin, sumCos) * 180 / .pi)
    }

    /// Returns the mean (or `fallback` when no samples arrived) and starts a new window.
    mutating func consume(fallback: Double?) -> Double? {
        let result = mean ?? fallback
        self = HeadingAverager()
        return result
    }
}
