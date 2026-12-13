import CoreLocation
import Foundation
import Observation

/// Magnetometer-only compass. Heading updates do not use GPS and do not need
/// location permission.
@MainActor
@Observable
final class HeadingService: NSObject {
    /// Degrees clockwise from magnetic north, for the top of the phone in portrait.
    private(set) var magneticHeading: Double?
    /// Estimated error in degrees; nil when unknown.
    private(set) var accuracy: Double?
    private(set) var isRunning = false

    var isAvailable: Bool { CLLocationManager.headingAvailable() }

    /// Called for every heading sample (used to feed dead reckoning).
    @ObservationIgnored var onHeading: ((Double) -> Void)?

    @ObservationIgnored private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.headingOrientation = .portrait
        // Fewer callbacks = less CPU. 2° is still smooth for the compass graphic.
        manager.headingFilter = 2
    }

    func start() {
        guard isAvailable, !isRunning else { return }
        isRunning = true
        manager.startUpdatingHeading()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopUpdatingHeading()
    }
}

extension HeadingService: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
        let magnetic = heading.magneticHeading, headingAccuracy = heading.headingAccuracy
        MainActor.assumeIsolated {
            guard headingAccuracy >= 0 else { return }
            magneticHeading = magnetic
            accuracy = headingAccuracy
            onHeading?(magnetic)
        }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        // Let iOS ask for the figure-8 calibration when the compass is badly off;
        // a wrong heading directly bends the whole track.
        true
    }
}
