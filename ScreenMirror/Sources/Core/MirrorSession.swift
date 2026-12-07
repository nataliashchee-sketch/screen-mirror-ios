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
    private var watchdog = LiveEdgeWatchdog()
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
                            self.watchdog = LiveEdgeWatchdog()
                            await self.sendToTV(cast: cast)
                        } else if self.phase == .live, cast.activity == .mirroring {
                            await self.keepTVAtLiveEdge(status: status, cast: cast)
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

    /// If the TV falls behind the iPhone (after a stall, for example), load
    /// the stream again so it jumps back to "now".
    private func keepTVAtLiveEdge(status: MirrorStatus, cast: CastManager) async {
        let paused = cast.playback.state == .paused
        switch watchdog.check(status: status, paused: paused, now: Date()) {
        case .fine:
            break
        case .log(let line):
            DiagnosticsLog.shared.add(line)
        case .reload(let reason):
            DiagnosticsLog.shared.add("mirror: TV fell behind (\(reason)), jumping to live")
            AppAnalytics.log("mirroring_catch_up", ["reason": reason])
            await sendToTV(cast: cast)
        }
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

/// Decides when the TV has fallen too far behind the live screen.
/// Segments are half a second long.
struct LiveEdgeWatchdog {
    enum Action: Equatable {
        case fine
        case log(String)
        case reload(String)
    }

    /// Segments behind that count as "late" (4 seconds).
    var maxLagSegments = 8
    /// Checks in a row that must be late before reloading.
    var lateChecksNeeded = 3
    /// Seconds without any download before the TV counts as stuck.
    var stuckSeconds: TimeInterval = 8
    /// Quiet time after a reload, while the TV starts again.
    var graceSeconds: TimeInterval = 12

    private var lateChecks = 0
    private var lastRequested = -1
    private var lastProgress: Date?
    private var lastReload: Date?
    private var started: Date?
    private var lastLog: Date?

    mutating func check(status: MirrorStatus, paused: Bool, now: Date) -> Action {
        if started == nil { started = now }
        let requested = status.requestedSequence ?? -1
        if requested != lastRequested {
            lastRequested = requested
            lastProgress = now
        }
        let since = lastReload ?? started!
        guard now.timeIntervalSince(since) >= graceSeconds, !paused else {
            lateChecks = 0
            return .fine
        }
        if let lag = status.tvLagSegments, lag > maxLagSegments {
            lateChecks += 1
        } else {
            lateChecks = 0
        }
        if lateChecks >= lateChecksNeeded {
            return reload("\(status.tvLagSegments ?? 0) segments behind", now: now)
        }
        if let progress = lastProgress, now.timeIntervalSince(progress) >= stuckSeconds,
           (status.newestSequence ?? -1) > requested {
            return reload("no downloads for \(Int(now.timeIntervalSince(progress))) s", now: now)
        }
        if lastLog == nil || now.timeIntervalSince(lastLog!) >= 30 {
            lastLog = now
            return .log("mirror: tv lag \(status.tvLagSegments.map(String.init) ?? "?") seg, dropped \(status.droppedFrames ?? 0)")
        }
        return .fine
    }

    private mutating func reload(_ reason: String, now: Date) -> Action {
        lateChecks = 0
        lastReload = now
        lastProgress = now
        return .reload(reason)
    }
}
