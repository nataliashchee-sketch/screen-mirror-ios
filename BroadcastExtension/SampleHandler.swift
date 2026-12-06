import Foundation
import ReplayKit

/// Receives the iPhone screen from iOS while "Screen Mirroring" broadcast runs
/// and serves it as a live HLS stream on the Wi-Fi network.
final class SampleHandler: RPBroadcastSampleHandler {
    private let store = HLSSegmentStore(windowSize: 6)
    private var writer: LiveStreamWriter?
    private var server: HTTPServer?
    private var config = MirrorConfig()
    private var configured = false
    private let lock = NSLock()
    private var startedAt = Date()
    private var sleepTimer: DispatchSourceTimer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        startedAt = Date()
        let server = HTTPServer(port: MirrorConstants.streamPort) { [weak self] request in
            self?.handle(request) ?? .notFound
        }
        do {
            try server.start()
        } catch {
            finishBroadcastWithError(NSError(domain: "ScreenMirror", code: 1, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("Could not start the stream. Please try again.", comment: "")
            ]))
            return
        }
        self.server = server
        // Use default settings if the app does not send its own within a moment.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.applyConfig(nil)
        }
    }

    override func broadcastFinished() {
        writer?.finish()
        server?.stop()
        sleepTimer?.cancel()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        lock.lock(); let writer = self.writer; lock.unlock()
        guard let writer else { return }
        switch sampleBufferType {
        case .video:
            writer.appendVideo(sampleBuffer)
        case .audioApp:
            writer.appendAudio(sampleBuffer)
        default:
            break
        }
    }

    private func applyConfig(_ newConfig: MirrorConfig?) {
        lock.lock()
        defer { lock.unlock() }
        if configured { return }
        configured = true
        if let newConfig { config = newConfig }
        writer = LiveStreamWriter(config: config, store: store)
        if config.sleepTimerMinutes > 0 {
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + .seconds(config.sleepTimerMinutes * 60))
            timer.setEventHandler { [weak self] in
                self?.finishBroadcastWithError(NSError(domain: "ScreenMirror", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("Sleep timer ended the screen mirroring.", comment: "")
                ]))
            }
            timer.resume()
            sleepTimer = timer
        }
    }

    private func handle(_ request: HTTPServer.Request) -> HTTPServer.Response {
        switch request.path {
        case MirrorConstants.playlistPath:
            guard let playlist = store.playlist() else { return .notFound }
            return .text(playlist, contentType: "application/vnd.apple.mpegurl")
        case "/init.mp4":
            guard let data = store.initialization() else { return .notFound }
            return HTTPServer.Response(contentType: "video/mp4", body: .data(data))
        case MirrorConstants.configPath:
            if let config = try? JSONDecoder().decode(MirrorConfig.self, from: request.body) {
                applyConfig(config)
            }
            return statusResponse()
        case MirrorConstants.statusPath:
            return statusResponse()
        case MirrorConstants.stopPath:
            DispatchQueue.global().async { [weak self] in
                self?.finishBroadcastWithError(NSError(domain: "ScreenMirror", code: 0, userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("Screen mirroring stopped.", comment: "")
                ]))
            }
            return statusResponse()
        default:
            if let sequence = HLSSegmentStore.sequence(fromPath: request.path), let data = store.segment(sequence: sequence) {
                return HTTPServer.Response(contentType: "video/iso.segment", body: .data(data))
            }
            return .notFound
        }
    }

    private func statusResponse() -> HTTPServer.Response {
        lock.lock(); let isConfigured = configured; let failed = writer?.isFailed ?? false; lock.unlock()
        let status = MirrorStatus(isStreaming: !failed && store.segmentCount >= 2, segmentCount: store.segmentCount, configured: isConfigured)
        let data = (try? JSONEncoder().encode(status)) ?? Data()
        return HTTPServer.Response(contentType: "application/json", body: .data(data))
    }
}
