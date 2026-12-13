import Foundation
import Observation

/// Owns the hike lifecycle.
///
/// Battery budget, in order of what runs when:
/// - **Start:** GPS on for a few seconds (one fix + declination), then GPS off for good. Tracking
///   starts right away; the one map download runs in a background URLSession and the map
///   appears when it lands (the Overpass server often takes 30–60 s). Terrain tiles for relief
///   shading download alongside it.
/// - **Tracking, app open:** motion coprocessor (pedometer) + magnetometer (compass). No GPS, no network.
/// - **Tracking, app asleep:** nothing of ours runs. The coprocessor still counts steps; on return we
///   query that history and lay it along the last heading as a dashed "estimated" segment.
@MainActor
@Observable
final class HikeController {
    enum Phase: Equatable {
        case idle
        case starting(String)
        case tracking
        case stopped
    }

    /// 15 miles. Large enough for a long day hike; 20 miles roughly doubles the download.
    static let mapRadius: Double = 15 * 1_609.344

    private(set) var phase: Phase = .idle
    private(set) var hike: HikeSession?
    private(set) var map: OfflineMap?
    /// Terrain heights for relief shading and contour lines; nil until downloaded (the map then draws flat).
    private(set) var elevation: ElevationGrid?
    var errorMessage: String?
    /// Why the map download gave up, shown next to a Retry button.
    private(set) var mapFailureReason: String?

    let heading = HeadingService()
    var pedometerAvailable: Bool { PedometerService.isAvailable }

    @ObservationIgnored private let locationFix = LocationFixService()
    @ObservationIgnored private let pedometer = PedometerService()
    @ObservationIgnored private let downloader = MapDownloader.shared
    @ObservationIgnored private let store = HikeStore()
    @ObservationIgnored private var averager = HeadingAverager()
    @ObservationIgnored private var liveBaseline: (steps: Int, distance: Double) = (0, 0)
    @ObservationIgnored private var liveRunning = false
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var startTask: Task<Void, Never>?

    init() {
        heading.onHeading = { [weak self] magnetic in
            guard let self, self.liveRunning else { return }
            self.averager.add(magnetic)
        }
        if let saved = store.loadHike() {
            hike = saved
            phase = saved.isActive ? .tracking : .stopped
            Task { [weak self, store] in
                let map = await store.loadMap()
                guard let self, let map, map.origin == self.hike?.origin, self.map == nil else { return }
                self.map = map
            }
            Task { [weak self, store] in
                let grid = await store.loadElevation()
                guard let self, let grid, grid.origin == self.hike?.origin, self.elevation == nil else { return }
                self.elevation = grid
            }
        }
        downloader.onEvent = { [weak self] event in self?.handleMapEvent(event) }
        downloader.reconnect()
    }

    // MARK: - Start / Stop

    func start() {
        guard startTask == nil, hike?.isActive != true else { return }
        errorMessage = nil
        startTask = Task {
            await runStart()
            startTask = nil
        }
    }

    func cancelStart() {
        startTask?.cancel()
    }

    /// After automatic retries ran out, e.g. once the hiker finds signal again.
    func retryMap() {
        guard let hike, hike.mapStatus == .failed else { return }
        mapFailureReason = nil
        self.hike?.mapStatus = .downloading
        persist(force: true)
        downloader.download(around: hike.origin, radius: Self.mapRadius)
    }

    func stop() async {
        guard hike?.isActive == true else { return }
        stopLive()
        // Pick up the last few seconds of steps that live updates hadn't delivered yet.
        await catchUp(source: .walked)
        hike?.endDate = Date()
        phase = .stopped
        persist(force: true)
    }

    /// "I'm here": the hiker moves their position to a spot they recognise on the map.
    func correctPosition(to point: MeterPoint) {
        guard hike?.isActive == true else { return }
        hike?.points.append(TrackPoint(position: point, time: Date(), source: .corrected))
        persist(force: true)
    }

    private func runStart() async {
        let previousPhase = phase
        do {
            phase = .starting("Finding you…")
            let fix = try await locationFix.acquireFix()
            try Task.checkCancellation()
            begin(with: fix)
        } catch is CancellationError {
            phase = previousPhase
        } catch {
            errorMessage = error.localizedDescription
            phase = previousPhase
        }
    }

    private func begin(with fix: LocationFixService.Fix) {
        let now = Date()
        hike = HikeSession(
            startDate: now,
            origin: fix.coordinate,
            declination: fix.declination ?? 0,
            sun: SolarCalculator.sunTimes(on: now, latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
            points: [TrackPoint(position: .zero, time: now, source: .start)],
            lastPedometerDate: now,
            mapStatus: .downloading
        )
        map = nil
        elevation = nil
        mapFailureReason = nil
        phase = .tracking
        persist(force: true)
        startLive()
        downloader.download(around: fix.coordinate, radius: Self.mapRadius)
    }

    private func handleMapEvent(_ event: MapDownloader.Event) {
        switch event {
        case .map(let map):
            // Ignore a late download for an earlier hike.
            guard let hike, map.origin == hike.origin else { return }
            self.map = map
            self.hike?.mapStatus = .ready
            persist(force: true)
            Task { [store] in try? await store.saveMap(map) }
        case .mapFailed(let reason):
            guard hike?.mapStatus == .downloading else { return }
            hike?.mapStatus = .failed
            mapFailureReason = reason
            persist(force: true)
        case .elevation(let grid):
            guard let hike, grid.origin == hike.origin else { return }
            elevation = grid
            Task { [store] in try? await store.saveElevation(grid) }
        case .elevationFailed:
            // The map works without relief shading; nothing to tell the hiker.
            break
        }
    }

    // MARK: - App lifecycle

    func appBecameActive() async {
        heading.start()
        guard hike?.isActive == true, !liveRunning else { return }
        await catchUp(source: .estimated)
        startLive()
    }

    func appEnteredBackground() {
        // Release the sensors: the coprocessor keeps counting steps on its own.
        heading.stop()
        if liveRunning { stopLive() }
        persist(force: true)
    }

    // MARK: - Dead reckoning

    private func startLive() {
        guard let from = hike?.lastPedometerDate, !liveRunning else { return }
        liveRunning = true
        liveBaseline = (0, 0)
        averager = HeadingAverager()
        heading.start()
        pedometer.startLive(from: from) { [weak self] sample in
            self?.handleLive(sample)
        }
    }

    private func stopLive() {
        liveRunning = false
        pedometer.stopLive()
    }

    private func handleLive(_ sample: PedometerService.Sample) {
        guard let hike, hike.isActive else { return }
        let distance = sample.distance - liveBaseline.distance
        let steps = sample.steps - liveBaseline.steps
        liveBaseline = (sample.steps, sample.distance)
        guard distance > 0 || steps > 0 else { return }

        let magnetic = averager.consume(fallback: heading.magneticHeading)
        let trueHeading = magnetic.map { Bearing.normalized($0 + hike.declination) }
        apply(distance: distance, steps: steps, trueHeading: trueHeading ?? hike.lastTrueHeading, source: .walked, at: sample.end)
        persist()
    }

    /// Applies steps the coprocessor recorded since the last update (e.g. while the app slept).
    private func catchUp(source: TrackPoint.Source) async {
        guard let from = hike?.lastPedometerDate else { return }
        let now = Date()
        let sample = await pedometer.query(from: from, to: now)
        guard hike?.isActive == true else { return }
        if let sample {
            apply(distance: sample.distance, steps: sample.steps, trueHeading: hike?.lastTrueHeading, source: source, at: now)
        } else {
            hike?.lastPedometerDate = now
        }
    }

    private func apply(distance: Double, steps: Int, trueHeading: Double?, source: TrackPoint.Source, at time: Date) {
        guard var h = hike else { return }
        h.steps += max(0, steps)
        h.distanceWalked += max(0, distance)
        h.lastPedometerDate = time
        if let trueHeading {
            h.lastTrueHeading = trueHeading
            // Without any compass reading we can count distance but not place it.
            if distance >= 0.5 {
                let next = DeadReckoning.advance(h.position, distance: distance, trueHeading: trueHeading)
                h.points.append(TrackPoint(position: next, time: time, source: source))
            }
        }
        hike = h
    }

    private func persist(force: Bool = false) {
        guard let hike, force || Date().timeIntervalSince(lastSave) > 20 else { return }
        lastSave = Date()
        do {
            try store.saveHike(hike)
        } catch {
            errorMessage = "Couldn't save the hike: \(error.localizedDescription)"
        }
    }
}
