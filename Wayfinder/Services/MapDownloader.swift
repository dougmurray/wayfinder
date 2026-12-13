import Foundation

/// Downloads everything the map needs, once, at Start:
/// - OpenStreetMap features (trails, water, forest, roads) from the public Overpass API;
/// - terrain tiles (elevation) from AWS Open Data, for relief shading and contour lines.
///
/// Uses a *background* URLSession: the Overpass server often thinks for 30–60 s
/// before it starts sending, and by then the hiker has usually locked the phone
/// and started walking. A background session keeps going while the app is
/// suspended and wakes it when files are ready. Transient errors are retried
/// with growing delays.
@MainActor
final class MapDownloader: NSObject {
    static let shared = MapDownloader()
    static let sessionIdentifier = "com.example.wayfinder.map-download"
    static let maxAttempts = 4

    enum Event: Sendable {
        case map(OfflineMap)
        /// No more automatic retries for the OpenStreetMap data.
        case mapFailed(String)
        case elevation(ElevationGrid)
        /// No terrain tile could be downloaded at all; the map still works, just flat.
        case elevationFailed
    }

    /// Everything needed to finish or retry one download, stored on the task so
    /// it survives the app being relaunched in the background.
    private struct Job: Codable {
        enum Kind: String, Codable { case osm, terrain }
        var kind: Kind
        var latitude: Double
        var longitude: Double
        var radius: Double
        var attempt: Int
        var tile: TerrainTiles.Tile?

        var origin: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
    }

    var endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    /// Set by the hike controller. Events that arrive before it is set are held until it is.
    var onEvent: ((Event) -> Void)? {
        didSet {
            guard let onEvent else { return }
            let pending = pendingEvents
            pendingEvents = []
            pending.forEach(onEvent)
        }
    }

    /// iOS hands this over when it relaunches the app to deliver background session events.
    var backgroundEventsCompletion: (() -> Void)?

    private var pendingEvents: [Event] = []
    private var work: [Task<Void, Never>] = []
    private var assembling: Set<String> = []

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForResource = 20 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// Creates the session so a download that finished while the app was not running gets delivered.
    func reconnect() {
        _ = session
    }

    func download(around origin: GeoPoint, radius: Double) {
        cancelAll()
        try? FileManager.default.removeItem(at: Self.terrainRoot)
        let base = Job(kind: .osm, latitude: origin.latitude, longitude: origin.longitude, radius: radius, attempt: 1)
        enqueue(base, after: 0)
        for tile in TerrainTiles.tiles(around: origin, radius: radius) {
            var job = base
            job.kind = .terrain
            job.tile = tile
            enqueue(job, after: 0)
        }
    }

    func cancelAll() {
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    private func enqueue(_ job: Job, after delay: TimeInterval) {
        var request: URLRequest
        switch job.kind {
        case .osm:
            let box = LocalProjection(origin: job.origin).boundingBox(radius: job.radius)
            let query = OverpassQuery.make(south: box.south, west: box.west, north: box.north, east: box.east)
            // Background sessions don't support request bodies on download tasks, so use GET.
            var unreserved = CharacterSet.alphanumerics
            unreserved.insert(charactersIn: "-._~")
            let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            request = URLRequest(url: URL(string: "\(endpoint.absoluteString)?data=\(encoded)")!)
        case .terrain:
            guard let tile = job.tile else { return }
            request = URLRequest(url: tile.url)
        }
        request.setValue("Wayfinder-iOS/0.1", forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        task.taskDescription = String(decoding: try! JSONEncoder().encode(job), as: UTF8.self)
        if delay > 0 { task.earliestBeginDate = Date().addingTimeInterval(delay) }
        task.resume()
    }

    private func job(from description: String?) -> Job? {
        description.flatMap { try? JSONDecoder().decode(Job.self, from: Data($0.utf8)) }
    }

    private func emit(_ event: Event) {
        if let onEvent { onEvent(event) } else { pendingEvents.append(event) }
    }

    /// Retries transient failures (overloaded server, flaky trailhead signal) with growing delays.
    private func retryOrFail(_ job: Job, reason: String) {
        guard job.attempt < Self.maxAttempts else {
            switch job.kind {
            case .osm: emit(.mapFailed(reason))
            case .terrain: giveUpOnTile(job)
            }
            return
        }
        var next = job
        next.attempt += 1
        enqueue(next, after: Double(job.attempt) * 15)
    }

    private func handleDownloaded(fileAt url: URL, status: Int, job: Job) {
        switch (job.kind, status) {
        case (.osm, 200):
            let origin = job.origin, radius = job.radius
            track(Task {
                do {
                    let map = try await Self.parse(fileAt: url, origin: origin, radius: radius)
                    emit(.map(map))
                } catch {
                    emit(.mapFailed("The map data couldn't be read."))
                }
                try? FileManager.default.removeItem(at: url)
            })
        case (.terrain, 200):
            guard let tile = job.tile else { return }
            let destination = Self.terrainFolder(for: job.origin).appending(path: "\(tile.key).png")
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            if (try? FileManager.default.moveItem(at: url, to: destination)) != nil {
                assembleTerrainIfComplete(job)
            } else {
                retryOrFail(job, reason: "")
            }
        case (_, 429), (_, 500...599):
            try? FileManager.default.removeItem(at: url)
            retryOrFail(job, reason: "The map server is busy (\(status)).")
        case (.osm, _):
            try? FileManager.default.removeItem(at: url)
            emit(.mapFailed("The map server returned an error (\(status))."))
        case (.terrain, _):
            // 403/404: no tile here (e.g. open ocean). Treat it as sea level.
            try? FileManager.default.removeItem(at: url)
            giveUpOnTile(job)
        }
    }

    /// Records an empty placeholder so the grid can still be assembled without this tile.
    private func giveUpOnTile(_ job: Job) {
        guard let tile = job.tile else { return }
        let folder = Self.terrainFolder(for: job.origin)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appending(path: "\(tile.key).png").path(), contents: Data())
        assembleTerrainIfComplete(job)
    }

    private func assembleTerrainIfComplete(_ job: Job) {
        let folder = Self.terrainFolder(for: job.origin)
        let expected = TerrainTiles.tiles(around: job.origin, radius: job.radius)
        let present = expected.filter { FileManager.default.fileExists(atPath: folder.appending(path: "\($0.key).png").path()) }
        guard present.count == expected.count, !assembling.contains(folder.path()) else { return }
        assembling.insert(folder.path())
        let origin = job.origin, radius = job.radius
        track(Task {
            let grid = await Self.assemble(folder: folder, tiles: expected, origin: origin, radius: radius)
            emit(grid.map(Event.elevation) ?? .elevationFailed)
            try? FileManager.default.removeItem(at: folder)
            assembling.remove(folder.path())
        })
    }

    private func track(_ task: Task<Void, Never>) {
        work.append(task)
    }

    private static var terrainRoot: URL {
        URL.cachesDirectory.appending(path: "Wayfinder/terrain", directoryHint: .isDirectory)
    }

    private static func terrainFolder(for origin: GeoPoint) -> URL {
        terrainRoot.appending(path: String(format: "%.5f_%.5f", origin.latitude, origin.longitude), directoryHint: .isDirectory)
    }

    @concurrent
    private static func parse(fileAt url: URL, origin: GeoPoint, radius: Double) async throws -> OfflineMap {
        let data = try Data(contentsOf: url)
        let overpass = try JSONDecoder().decode(OverpassResponse.self, from: data)
        return OfflineMap(overpass: overpass, origin: origin, radius: radius)
    }

    /// Nil when not a single tile could be decoded.
    @concurrent
    private static func assemble(folder: URL, tiles: [TerrainTiles.Tile], origin: GeoPoint, radius: Double) async -> ElevationGrid? {
        var decoded: [TerrainTiles.Tile: [Float]] = [:]
        for tile in tiles {
            if let data = try? Data(contentsOf: folder.appending(path: "\(tile.key).png")), !data.isEmpty,
               let heights = TerrainTiles.decode(png: data) {
                decoded[tile] = heights
            }
        }
        guard !decoded.isEmpty else { return nil }
        return TerrainTiles.assemble(origin: origin, radius: radius, tiles: decoded)
    }
}

extension MapDownloader: URLSessionDownloadDelegate {
    // The session's delegate queue is main, so these run on the main thread.

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let description = downloadTask.taskDescription
        // The system deletes `location` when this method returns, so move it first.
        let kept = FileManager.default.temporaryDirectory.appending(path: "download-\(UUID().uuidString)")
        let moved = (try? FileManager.default.moveItem(at: location, to: kept)) != nil
        MainActor.assumeIsolated {
            guard let job = job(from: description) else { return }
            if moved {
                handleDownloaded(fileAt: kept, status: status, job: job)
            } else {
                retryOrFail(job, reason: "The map download couldn't be saved.")
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return } // success is handled in didFinishDownloadingTo
        let cancelled = (error as? URLError)?.code == .cancelled
        let description = task.taskDescription
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            guard !cancelled, let job = job(from: description) else { return }
            retryOrFail(job, reason: message)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            // Let parsing finish before telling iOS it may suspend the app again.
            let pending = work
            work = []
            Task {
                for task in pending { await task.value }
                backgroundEventsCompletion?()
                backgroundEventsCompletion = nil
            }
        }
    }
}
