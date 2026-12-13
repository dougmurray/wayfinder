import Foundation

/// Keeps the current hike and its map on disk (Application Support), so both
/// survive the app being killed and nothing has to be downloaded again.
struct HikeStore: Sendable {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Wayfinder", directoryHint: .isDirectory)
    }

    private var hikeURL: URL { directory.appending(path: "current-hike.json") }
    private var mapURL: URL { directory.appending(path: "map.json") }

    func loadHike() -> HikeSession? { load(HikeSession.self, from: hikeURL) }
    func saveHike(_ hike: HikeSession) throws { try save(hike, to: hikeURL) }

    @concurrent
    func loadMap() async -> OfflineMap? { load(OfflineMap.self, from: mapURL) }
    @concurrent
    func saveMap(_ map: OfflineMap) async throws { try save(map, to: mapURL) }

    private var elevationURL: URL { directory.appending(path: "elevation.bin") }

    @concurrent
    func loadElevation() async -> ElevationGrid? {
        (try? Data(contentsOf: elevationURL)).flatMap(ElevationGrid.init(encoded:))
    }

    @concurrent
    func saveElevation(_ grid: ElevationGrid) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try grid.encoded().write(to: elevationURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
