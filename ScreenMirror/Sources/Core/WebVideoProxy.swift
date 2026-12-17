import Foundation

/// Relays web video playlists (HLS) through the iPhone. Many sites only send
/// video to requests that carry the page's cookies and address, which the TV
/// doesn't have. The iPhone fetches with them and passes the data on.
final class WebVideoProxy {
    static let shared = WebVideoProxy()

    private let lock = NSLock()
    private var referer: String?
    private var userAgent: String?
    private var cookies: [HTTPCookie] = []
    private var maxHeight = 0
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    func prepare(cookies: [HTTPCookie], referer: String?, userAgent: String?, maxHeight: Int = 0) {
        lock.lock()
        self.maxHeight = maxHeight
        self.cookies = cookies
        self.referer = referer
        self.userAgent = userAgent
        lock.unlock()
    }

    /// The address the TV uses instead of `url`.
    func proxiedURL(for url: URL, base: URL) -> URL {
        base.appendingPathComponent("proxy").appendingPathComponent(Self.encode(url.absoluteString)).appendingPathComponent(Self.safeName(url))
    }

    static func encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ token: String) -> String? {
        var base64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func safeName(_ url: URL) -> String {
        let name = url.lastPathComponent
        let allowed = name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) }
        return (name.isEmpty || !allowed) ? "media" : name
    }

    /// Keeps only the picture sizes up to `maxHeight` in a master playlist, so
    /// the TV can't pick a size the Wi-Fi or internet can't keep up with.
    /// If no size is small enough, keeps the smallest one.
    static func limitQuality(_ text: String, maxHeight: Int) -> String {
        guard maxHeight > 0, text.contains("#EXT-X-STREAM-INF") else { return text }
        let lines = text.components(separatedBy: .newlines)
        struct Variant { let info: Int; let uri: Int; let height: Int? }
        var variants: [Variant] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                var uri = index + 1
                while uri < lines.count, lines[uri].trimmingCharacters(in: .whitespaces).isEmpty || lines[uri].hasPrefix("#") { uri += 1 }
                if uri < lines.count {
                    variants.append(Variant(info: index, uri: uri, height: Self.height(in: line)))
                    index = uri
                }
            }
            index += 1
        }
        let sized = variants.filter { $0.height != nil }
        guard !sized.isEmpty else { return text }
        var keep = sized.filter { $0.height! <= maxHeight }
        if keep.isEmpty, let smallest = sized.min(by: { $0.height! < $1.height! }) { keep = [smallest] }
        let keptLines = Set(keep.flatMap { [$0.info, $0.uri] })
        let dropped = Set(variants.flatMap { [$0.info, $0.uri] }).subtracting(keptLines)
        return lines.enumerated().filter { !dropped.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }

    /// The shorter side of RESOLUTION=1920x1080 (so portrait videos count the same).
    private static func height(in line: String) -> Int? {
        guard let range = line.range(of: "RESOLUTION=") else { return nil }
        let value = line[range.upperBound...].prefix { $0.isNumber || $0 == "x" || $0 == "X" }
        let parts = value.lowercased().split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return min(parts[0], parts[1])
    }

    /// Rewrites every address in an HLS playlist so the TV fetches it through the proxy.
    static func rewritePlaylist(_ text: String, source: URL, base: URL) -> String {
        func proxied(_ value: String) -> String {
            guard let absolute = URL(string: value, relativeTo: source)?.absoluteURL else { return value }
            return WebVideoProxy.shared.proxiedURL(for: absolute, base: base).absoluteString
        }
        return text.components(separatedBy: .newlines).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if !trimmed.hasPrefix("#") { return proxied(trimmed) }
            guard let range = trimmed.range(of: "URI=\"") else { return line }
            let rest = trimmed[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return line }
            let value = String(rest[..<end])
            return trimmed.replacingCharacters(in: range.upperBound..<end, with: proxied(value))
        }.joined(separator: "\n")
    }

    func handle(_ request: HTTPServer.Request, base: URL) -> HTTPServer.Response {
        let parts = request.path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "proxy", let text = Self.decode(String(parts[1])), let url = URL(string: text),
              url.scheme?.hasPrefix("http") == true else { return .notFound }
        var upstream = URLRequest(url: url)
        lock.lock()
        if let referer { upstream.setValue(referer, forHTTPHeaderField: "Referer") }
        if let referer, let origin = URL(string: referer).flatMap({ u in u.host().map { "\(u.scheme ?? "https")://\($0)" } }) {
            upstream.setValue(origin, forHTTPHeaderField: "Origin")
        }
        if let userAgent { upstream.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        let maxHeight = self.maxHeight
        let host = url.host() ?? ""
        let matching = cookies.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return host == domain || host.hasSuffix("." + domain)
        }
        lock.unlock()
        HTTPCookie.requestHeaderFields(with: matching).forEach { upstream.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let range = request.headers["range"] { upstream.setValue(range, forHTTPHeaderField: "Range") }
        let session = self.session
        return HTTPServer.Response(contentType: "application/octet-stream", body: .deferred { done in
            session.dataTask(with: upstream) { data, response, error in
                guard let data, let http = response as? HTTPURLResponse else {
                    DiagnosticsLog.shared.add("proxy failed: \(error?.localizedDescription ?? "no data")")
                    done(.text("Bad gateway", status: 502))
                    return
                }
                let type = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
                if http.statusCode >= 400 { DiagnosticsLog.shared.add("proxy: HTTP \(http.statusCode)") }
                if let text = String(data: data.prefix(7), encoding: .utf8), text == "#EXTM3U",
                   let playlist = String(data: data, encoding: .utf8) {
                    let limited = WebVideoProxy.limitQuality(playlist, maxHeight: maxHeight)
                    let rewritten = WebVideoProxy.rewritePlaylist(limited, source: http.url ?? url, base: base)
                    done(.text(rewritten, contentType: "application/vnd.apple.mpegurl"))
                    return
                }
                var headers: [String: String] = [:]
                if let contentRange = http.value(forHTTPHeaderField: "Content-Range") { headers["Content-Range"] = contentRange }
                done(HTTPServer.Response(status: http.statusCode, contentType: type, body: .data(data), extraHeaders: headers))
            }.resume()
        })
    }
}
