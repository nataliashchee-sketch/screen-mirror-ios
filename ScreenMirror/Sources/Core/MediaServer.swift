import Foundation
import UniformTypeIdentifiers

/// Serves the user's photos, videos and documents to the TV over Wi-Fi.
final class MediaServer {
    static let shared = MediaServer()

    private let lock = NSLock()
    private var files: [String: (url: URL, type: String)] = [:]
    private var pages: [String: (data: Data, type: String)] = [:]
    private var server: HTTPServer?
    var uploadHandler: ((HTTPServer.Request) -> HTTPServer.Response)?

    private init() {}

    func startIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        // iOS can stop the listener while the app is in the background; start a new one then.
        if let server, !server.hasFailed { return }
        server?.stop()
        let server = HTTPServer(port: MirrorConstants.mediaPort) { [weak self] request in
            self?.handle(request) ?? .notFound
        }
        try? server.start()
        self.server = server
    }

    /// Returns a URL the TV can open, or nil if the phone has no Wi-Fi address.
    func publish(file url: URL, contentType: String? = nil) -> URL? {
        startIfNeeded()
        guard let ip = NetworkInfo.wifiIPv4Address() else { return nil }
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        let token = UUID().uuidString.prefix(8).lowercased()
        let type = contentType ?? MediaServer.mimeType(forExtension: ext)
        lock.lock(); files["\(token).\(ext)"] = (url, type); lock.unlock()
        return URL(string: "http://\(ip):\(MirrorConstants.mediaPort)/media/\(token).\(ext)")
    }

    /// Publishes in-memory content (for example a JPEG or an HTML page) at a fixed name.
    func publish(data: Data, name: String, contentType: String) -> URL? {
        startIfNeeded()
        guard let ip = NetworkInfo.wifiIPv4Address() else { return nil }
        lock.lock(); pages[name] = (data, contentType); lock.unlock()
        return URL(string: "http://\(ip):\(MirrorConstants.mediaPort)/page/\(name)")
    }

    func baseURL() -> URL? {
        startIfNeeded()
        guard let ip = NetworkInfo.wifiIPv4Address() else { return nil }
        return URL(string: "http://\(ip):\(MirrorConstants.mediaPort)")
    }

    func clear() {
        lock.lock(); files.removeAll(); lock.unlock()
    }

    private func handle(_ request: HTTPServer.Request) -> HTTPServer.Response {
        let name = (request.path as NSString).lastPathComponent
        if request.path.hasPrefix("/media/") {
            lock.lock(); let entry = files[name]; lock.unlock()
            guard let entry else { return .notFound }
            return HTTPServer.Response(contentType: entry.type, body: .file(entry.url))
        }
        if request.path.hasPrefix("/page/") {
            lock.lock(); let entry = pages[name]; lock.unlock()
            guard let entry else { return .notFound }
            return HTTPServer.Response(contentType: entry.type, body: .data(entry.data))
        }
        if request.path.hasPrefix("/proxy/"), let ip = NetworkInfo.wifiIPv4Address(),
           let base = URL(string: "http://\(ip):\(MirrorConstants.mediaPort)") {
            return WebVideoProxy.shared.handle(request, base: base)
        }
        if let uploadHandler, request.path.hasPrefix("/party") {
            return uploadHandler(request)
        }
        return .notFound
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m3u8": return "application/x-mpegURL"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        case "html": return "text/html; charset=utf-8"
        default:
            return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
