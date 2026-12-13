import CoreLocation
import Foundation

/// Takes the one GPS fix the app is allowed, at Start, then switches GPS off.
///
/// While GPS is briefly on it also reads a compass sample: with a location,
/// iOS reports both the magnetic and the true heading, and their difference is
/// the local magnetic declination. We store that, so the track can be drawn
/// against true north for the rest of the hike without GPS.
@MainActor
final class LocationFixService: NSObject {
    struct Fix: Sendable {
        var coordinate: GeoPoint
        var accuracy: Double
        /// Degrees to add to a magnetic heading to get a true heading; nil if no compass.
        var declination: Double?
    }

    enum FixError: LocalizedError {
        case denied
        case noFix

        var errorDescription: String? {
            switch self {
            case .denied: "Location access is off. Turn it on in Settings › Wayfinder so Start can find where you are."
            case .noFix: "Couldn't get a location fix. Step into the open sky and try again."
            }
        }
    }

    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var best: CLLocation?
    private var declination: Double?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.headingOrientation = .portrait
    }

    /// - Parameters:
    ///   - goodAccuracy: stop as soon as a fix is at least this accurate (meters).
    ///   - timeout: give up waiting after this long and use the best fix so far.
    func acquireFix(goodAccuracy: Double = 25, timeout: TimeInterval = 25) async throws -> Fix {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            await withCheckedContinuation { authorizationWaiters.append($0) }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted: throw FixError.denied
        default: break
        }

        best = nil
        declination = nil
        let compassAvailable = CLLocationManager.headingAvailable()
        manager.startUpdatingLocation()
        if compassAvailable { manager.startUpdatingHeading() }
        defer {
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            if let best, best.horizontalAccuracy <= goodAccuracy, declination != nil || !compassAvailable {
                break
            }
            try await Task.sleep(for: .milliseconds(250))
        }

        // A rough fix is still far better than nothing for picking the map area.
        guard let best, best.horizontalAccuracy <= 500 else { throw FixError.noFix }
        return Fix(
            coordinate: GeoPoint(latitude: best.coordinate.latitude, longitude: best.coordinate.longitude),
            accuracy: best.horizontalAccuracy,
            declination: declination
        )
    }
}

extension LocationFixService: CLLocationManagerDelegate {
    // CLLocationManager calls its delegate on the thread it was created on, which is main.

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            guard status != .notDetermined else { return }
            let waiters = authorizationWaiters
            authorizationWaiters = []
            waiters.forEach { $0.resume() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            for location in locations where location.horizontalAccuracy >= 0 {
                if best == nil || location.horizontalAccuracy < best!.horizontalAccuracy {
                    best = location
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
        let trueHeading = heading.trueHeading, magnetic = heading.magneticHeading, accuracy = heading.headingAccuracy
        MainActor.assumeIsolated {
            guard trueHeading >= 0, accuracy >= 0 else { return }
            declination = Bearing.signed(trueHeading - magnetic)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Transient errors (e.g. kCLErrorLocationUnknown) are expected while GPS warms up;
        // the timeout in acquireFix handles the case where no fix ever arrives.
    }
}
