import CoreMotion
import Foundation

/// Step counting runs on the iPhone's low-power motion coprocessor, which keeps
/// counting (and keeps 7 days of history) even while the app is suspended.
@MainActor
final class PedometerService {
    struct Sample: Sendable {
        var steps: Int
        /// Meters; estimated from steps when the device does not report distance.
        var distance: Double
        var end: Date
    }

    static var isAvailable: Bool { CMPedometer.isStepCountingAvailable() }

    private let pedometer = CMPedometer()
    /// Bumped on every start/stop so late callbacks from an old session are ignored.
    private var generation = 0

    /// Live, cumulative counts since `start`. Delivered on the main actor.
    func startLive(from start: Date, handler: @escaping @MainActor @Sendable (Sample) -> Void) {
        generation += 1
        let current = generation
        pedometer.startUpdates(from: start) { @Sendable [weak self] data, _ in
            guard let sample = data.map(Self.sample) else { return }
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                handler(sample)
            }
        }
    }

    func stopLive() {
        generation += 1
        pedometer.stopUpdates()
    }

    /// Steps recorded by the coprocessor in a past interval (e.g. while the app was asleep).
    func query(from start: Date, to end: Date) async -> Sample? {
        guard Self.isAvailable, end > start else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { @Sendable data, _ in
                continuation.resume(returning: data.map(Self.sample))
            }
        }
    }

    private nonisolated static func sample(_ data: CMPedometerData) -> Sample {
        let steps = data.numberOfSteps.intValue
        let distance = data.distance?.doubleValue ?? Double(steps) * DeadReckoning.fallbackStrideMeters
        return Sample(steps: steps, distance: distance, end: data.endDate)
    }
}
