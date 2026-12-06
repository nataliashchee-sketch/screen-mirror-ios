import Foundation

/// Serves a LiveStreamWriter's HLS stream over HTTP.
final class LiveStreamServer {
    let store = HLSSegmentStore(windowSize: 6)
    private var server: HTTPServer?
    let port: UInt16
    var extraHandler: ((HTTPServer.Request) -> HTTPServer.Response?)?

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        let server = HTTPServer(port: port) { [weak self] request in
            guard let self else { return .notFound }
            if let extra = self.extraHandler?(request) { return extra }
            return LiveStreamServer.respond(to: request, store: self.store)
        }
        try server.start()
        self.server = server
    }

    func stop() {
        server?.stop()
        server = nil
        store.reset()
    }

    static func respond(to request: HTTPServer.Request, store: HLSSegmentStore) -> HTTPServer.Response {
        switch request.path {
        case MirrorConstants.playlistPath:
            guard let playlist = store.playlist() else { return .notFound }
            return .text(playlist, contentType: "application/vnd.apple.mpegurl")
        case "/init.mp4":
            guard let data = store.initialization() else { return .notFound }
            return HTTPServer.Response(contentType: "video/mp4", body: .data(data))
        default:
            if let sequence = HLSSegmentStore.sequence(fromPath: request.path), let data = store.segment(sequence: sequence) {
                return HTTPServer.Response(contentType: "video/iso.segment", body: .data(data))
            }
            return .notFound
        }
    }
}
