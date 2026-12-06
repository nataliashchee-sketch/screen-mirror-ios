import Foundation
import Observation

/// Watches the screen broadcast extension and sends its live stream to the TV.
@MainActor
@Observable
final class MirrorSession {
    enum Phase: Equatable {
        case idle
        case waitingForBroadcast
        case preparingStream
        case live
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private var pollTask: Task<Void, Never>?
    private var castSent = false
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        return URLSession(configuration: config)
    }()

    private var localBase: URL { URL(string: "http://127.0.0.1:\(MirrorConstants.streamPort)")! }

    /// Call when the user opens the system broadcast sheet.
    func beginWatching(cast: CastManager, settings: AppSettings) {
        pollTask?.cancel()
        castSent = false
        phase = .waitingForBroadcast
        pollTask = Task { [weak self] in
            var configSent = false
            var idleRounds = 0
            while !Task.isCancelled {
                guard let self else { return }
                if let status = await self.fetchStatus(config: configSent ? nil : MirrorConfig(
                    quality: settings.quality,
                    includeAudio: settings.mirrorAudio,
                    sleepTimerMinutes: settings.defaultSleepMinutes)) {
                    configSent = true
                    idleRounds = 0
                    if status.isStreaming {
                        if !self.castSent {
                            self.castSent = true
                            await self.sendToTV(cast: cast)
                        }
                    } else if self.phase == .waitingForBroadcast {
                        self.phase = .preparingStream
                    }
                } else {
                    idleRounds += 1
                    if self.castSent {
                        // Broadcast ended.
                        self.phase = .idle
                        self.castSent = false
                        if cast.activity == .mirroring { cast.stopCasting() }
                        return
                    }
                    // Stop waiting after 2 minutes without a broadcast.
                    if idleRounds > 120 { self.phase = .idle; return }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop(cast: CastManager) {
        pollTask?.cancel()
        pollTask = nil
        var request = URLRequest(url: localBase.appendingPathComponent(String(MirrorConstants.stopPath.dropFirst())))
        request.httpMethod = "POST"
        session.dataTask(with: request).resume()
        if cast.activity == .mirroring { cast.stopCasting() }
        phase = .idle
        castSent = false
    }

    /// Re-sends the live stream to the TV (for example after switching TVs).
    func resend(cast: CastManager) async {
        guard phase == .live else { return }
        await sendToTV(cast: cast)
    }

    private func sendToTV(cast: CastManager) async {
        guard let ip = NetworkInfo.wifiIPv4Address(),
              let url = URL(string: "http://\(ip):\(MirrorConstants.streamPort)\(MirrorConstants.playlistPath)") else {
            phase = .failed(String(localized: "Your iPhone is not connected to Wi-Fi."))
            return
        }
        DiagnosticsLog.shared.add("mirror: stream ready, sending to TV")
        let media = CastMedia(url: url, contentType: "application/x-mpegURL", title: String(localized: "iPhone Screen"), isLive: true, fragmentedMP4: true)
        if await cast.cast(media, as: .mirroring) {
            phase = .live
            Feedback.success()
            AppAnalytics.log("mirroring_started", ["quality": AppSettings.shared.quality.rawValue])
        } else {
            phase = .failed(cast.lastError ?? String(localized: "The TV could not open the stream."))
        }
    }

    private func fetchStatus(config: MirrorConfig?) async -> MirrorStatus? {
        var request: URLRequest
        if let config {
            request = URLRequest(url: localBase.appendingPathComponent(String(MirrorConstants.configPath.dropFirst())))
            request.httpMethod = "POST"
            request.httpBody = try? JSONEncoder().encode(config)
        } else {
            request = URLRequest(url: localBase.appendingPathComponent(String(MirrorConstants.statusPath.dropFirst())))
        }
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        return try? JSONDecoder().decode(MirrorStatus.self, from: data)
    }
}
