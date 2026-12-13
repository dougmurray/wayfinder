import Foundation

/// Downloads OpenStreetMap features around a point from the public Overpass API.
/// Called once per hike, at Start; the app makes no network requests afterward.
struct MapDownloader: Sendable {
    enum DownloadError: LocalizedError {
        case server(status: Int)

        var errorDescription: String? {
            switch self {
            case .server(429): "The map server is busy. Wait a minute and try again."
            case .server(504): "The map server timed out. Try again."
            case .server(let status): "The map server returned an error (\(status))."
            }
        }
    }

    var endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    @concurrent
    func download(around origin: GeoPoint, radius: Double) async throws -> OfflineMap {
        let box = LocalProjection(origin: origin).boundingBox(radius: radius)
        let query = OverpassQuery.make(south: box.south, west: box.west, north: box.north, east: box.east)

        var request = URLRequest(url: endpoint, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Wayfinder-iOS/0.1", forHTTPHeaderField: "User-Agent")
        // Form-encode strictly: the query contains =, ~, ^, | and quotes.
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        request.httpBody = Data("data=\(encoded)".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DownloadError.server(status: http.statusCode)
        }
        let overpass = try JSONDecoder().decode(OverpassResponse.self, from: data)
        return OfflineMap(overpass: overpass, origin: origin, radius: radius)
    }
}
