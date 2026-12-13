import Foundation

/// Downloads OpenStreetMap features around a point from the public Overpass API.
///
/// Uses a *background* URLSession: the Overpass server often thinks for 30–60 s
/// before it starts sending, and by then the hiker has usually locked the phone
/// and started walking. A background session keeps going while the app is
/// suspended and wakes it when the file is ready. Transient server errors are
/// retried with a delay.
@MainActor
final class MapDownloader: NSObject {
    static let shared = MapDownloader()
    static let sessionIdentifier = "com.example.wayfinder.map-download"
    static let maxAttempts = 4

    enum Event: Sendable {
        case finished(OfflineMap)
        /// No more automatic retries.
        case failed(String)
    }

    /// Everything needed to finish or retry a download, stored on the task so
    /// it survives the app being relaunched in the background.
    private struct Job: Codable {
        var latitude: Double
        var longitude: Double
        var radius: Double
        var attempt: Int

        var origin: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
    }

    var endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    /// Set by the hike controller. Events that arrive before it is set are held until it is.
    var onEvent: ((Event) -> Void)? {
        didSet {
            if let pending = pendingEvent, let onEvent {
                pendingEvent = nil
                onEvent(pending)
            }
        }
    }

    /// iOS hands this over when it relaunches the app to deliver background session events.
    var backgroundEventsCompletion: (() -> Void)?

    private var pendingEvent: Event?
    private var parseTask: Task<Void, Never>?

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
        enqueue(Job(latitude: origin.latitude, longitude: origin.longitude, radius: radius, attempt: 1), after: 0)
    }

    func cancelAll() {
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    private func enqueue(_ job: Job, after delay: TimeInterval) {
        let box = LocalProjection(origin: job.origin).boundingBox(radius: job.radius)
        let query = OverpassQuery.make(south: box.south, west: box.west, north: box.north, east: box.east)

        // Background sessions don't support request bodies on download tasks, so use GET.
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        var request = URLRequest(url: URL(string: "\(endpoint.absoluteString)?data=\(encoded)")!)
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
        if let onEvent { onEvent(event) } else { pendingEvent = event }
    }

    /// Retries transient failures (overloaded server, flaky trailhead signal) with growing delays.
    private func retryOrFail(_ job: Job, reason: String) {
        guard job.attempt < Self.maxAttempts else {
            emit(.failed(reason))
            return
        }
        var next = job
        next.attempt += 1
        enqueue(next, after: Double(job.attempt) * 15)
    }

    private func handleDownloaded(fileAt url: URL, status: Int, job: Job) {
        switch status {
        case 200:
            let origin = job.origin, radius = job.radius
            parseTask = Task {
                do {
                    let map = try await Self.parse(fileAt: url, origin: origin, radius: radius)
                    emit(.finished(map))
                } catch {
                    emit(.failed("The map data couldn't be read."))
                }
                try? FileManager.default.removeItem(at: url)
            }
        case 429, 502, 503, 504:
            try? FileManager.default.removeItem(at: url)
            retryOrFail(job, reason: "The map server is busy (\(status)).")
        default:
            try? FileManager.default.removeItem(at: url)
            emit(.failed("The map server returned an error (\(status))."))
        }
    }

    @concurrent
    private static func parse(fileAt url: URL, origin: GeoPoint, radius: Double) async throws -> OfflineMap {
        let data = try Data(contentsOf: url)
        let overpass = try JSONDecoder().decode(OverpassResponse.self, from: data)
        return OfflineMap(overpass: overpass, origin: origin, radius: radius)
    }
}

extension MapDownloader: URLSessionDownloadDelegate {
    // The session's delegate queue is main, so these run on the main thread.

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let description = downloadTask.taskDescription
        // The system deletes `location` when this method returns, so move it first.
        let kept = FileManager.default.temporaryDirectory.appending(path: "overpass-\(UUID().uuidString).json")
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
            let parse = parseTask
            Task {
                await parse?.value
                backgroundEventsCompletion?()
                backgroundEventsCompletion = nil
            }
        }
    }
}
