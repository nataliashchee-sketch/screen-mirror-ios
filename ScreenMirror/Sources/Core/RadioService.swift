import Foundation

/// Free internet radio stations from radio-browser.info (no account, no key).
struct RadioStation: Identifiable, Codable, Hashable {
    let stationuuid: String
    let name: String
    let url_resolved: String
    let favicon: String?
    let codec: String?
    let bitrate: Int?
    let country: String?
    let tags: String?

    var id: String { stationuuid }
    var streamURL: URL? { URL(string: url_resolved) }
    var iconURL: URL? {
        guard let favicon, favicon.hasPrefix("http") else { return nil }
        return URL(string: favicon)
    }

    /// The type to tell the TV, from the codec and address.
    var contentType: String {
        let codec = (codec ?? "").lowercased()
        if url_resolved.lowercased().contains(".m3u8") { return "application/x-mpegURL" }
        if codec.contains("aac") { return "audio/aac" }
        if codec.contains("ogg") { return "audio/ogg" }
        return "audio/mpeg"
    }

    var subtitle: String {
        var parts: [String] = []
        if let country, !country.isEmpty { parts.append(country) }
        if let codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if let bitrate, bitrate > 0 { parts.append("\(bitrate) kbps") }
        return parts.joined(separator: " · ")
    }
}

enum RadioService {
    private static let servers = ["de1.api.radio-browser.info", "nl1.api.radio-browser.info", "at1.api.radio-browser.info"]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.httpAdditionalHeaders = ["User-Agent": "ScreenMirrorApp/1.0"]
        return URLSession(configuration: config)
    }()

    /// Popular stations in the person's country (or worldwide).
    static func popular(countryCode: String?) async throws -> [RadioStation] {
        if let code = countryCode?.uppercased(), code.count == 2 {
            let local = try await fetch(path: "/json/stations/bycountrycodeexact/\(code)", query: baseQuery)
            if !local.isEmpty { return local }
        }
        return try await fetch(path: "/json/stations/topclick/60", query: [URLQueryItem(name: "hidebroken", value: "true")])
    }

    static func search(_ text: String) async throws -> [RadioStation] {
        try await fetch(path: "/json/stations/search", query: baseQuery + [URLQueryItem(name: "name", value: text)])
    }

    private static var baseQuery: [URLQueryItem] {
        [URLQueryItem(name: "order", value: "clickcount"), URLQueryItem(name: "reverse", value: "true"),
         URLQueryItem(name: "hidebroken", value: "true"), URLQueryItem(name: "limit", value: "60")]
    }

    static func url(server: String, path: String, query: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = server
        components.path = path
        components.queryItems = query
        return components.url
    }

    private static func fetch(path: String, query: [URLQueryItem]) async throws -> [RadioStation] {
        var lastError: Error = URLError(.cannotFindHost)
        for server in servers {
            guard let url = url(server: server, path: path, query: query) else { continue }
            do {
                let (data, _) = try await session.data(from: url)
                return try decode(data)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    static func decode(_ data: Data) throws -> [RadioStation] {
        let stations = try JSONDecoder().decode([RadioStation].self, from: data)
        var seen = Set<String>()
        return stations.filter { station in
            guard station.streamURL != nil, !station.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return seen.insert(station.url_resolved).inserted
        }
    }

    // MARK: Favorites

    private static let favoritesKey = "radioFavorites"

    static func favorites() -> [RadioStation] {
        guard let data = UserDefaults.standard.data(forKey: favoritesKey) else { return [] }
        return (try? JSONDecoder().decode([RadioStation].self, from: data)) ?? []
    }

    static func setFavorites(_ stations: [RadioStation]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(stations), forKey: favoritesKey)
    }
}
