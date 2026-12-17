import Foundation
import Network

/// A TV or streaming device found on the local network.
struct TVDevice: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case chromecast
        case dlna
    }

    let id: String
    var name: String
    var model: String
    var kind: Kind
    /// Where to connect for Chromecast devices.
    var endpoint: NWEndpoint?
    /// AVTransport control URL for DLNA devices.
    var controlURL: URL?
    /// RenderingControl URL for DLNA devices (volume).
    var renderingURL: URL? = nil

    var symbolName: String {
        switch kind {
        case .chromecast:
            let lower = (model + " " + name).lowercased()
            if lower.contains("speaker") || lower.contains("audio") || lower.contains("nest mini") || lower.contains("home mini") {
                return "hifispeaker.fill"
            }
            if lower.contains("chromecast") && !lower.contains("tv") { return "tv.and.mediabox.fill" }
            return "tv.fill"
        case .dlna:
            return "tv.inset.filled"
        }
    }

    var kindLabel: String {
        switch kind {
        case .chromecast: return model.isEmpty ? "Google Cast" : model
        case .dlna: return model.isEmpty ? "Smart TV (DLNA)" : model
        }
    }

    static func == (lhs: TVDevice, rhs: TVDevice) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the TV is doing right now.
struct PlaybackStatus: Equatable {
    enum State: String {
        case idle, buffering, playing, paused
    }

    var state: State = .idle
    var currentTime: Double = 0
    var duration: Double = 0
    var volume: Double = 1
    var isMuted = false
    /// Why the TV stopped (for example "FINISHED" or "ERROR"), when it reports it.
    var idleReason: String?

    /// Our idle reason when the player app on the TV was closed.
    static let playerClosed = "PLAYER_CLOSED"
    /// Idle reasons that mean nothing is on the TV any more.
    static let endedReasons: Set<String> = ["FINISHED", "CANCELLED", "INTERRUPTED", "ERROR", playerClosed]

    var hasEnded: Bool { state == .idle && idleReason.map { PlaybackStatus.endedReasons.contains($0) } == true }
}

enum CastError: LocalizedError {
    case notConnected
    case timeout
    case launchFailed(String)
    case loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return String(localized: "The TV is not connected.")
        case .timeout: return String(localized: "The TV did not answer in time.")
        case .launchFailed(let reason): return String(localized: "The TV could not open the player (\(reason)).")
        case .loadFailed(let reason): return String(localized: "The TV could not play this (\(reason)).")
        }
    }
}

/// Media the TV should play.
struct CastMedia {
    var url: URL
    var contentType: String
    var title: String
    var isLive = false
    var startTime: Double = 0
    var autoplay = true
    /// Our own live streams use fMP4 HLS segments; websites usually use MPEG-TS.
    var fragmentedMP4 = false
    var imageURL: URL? = nil
    var artist: String? = nil
}

/// Common interface for Chromecast and DLNA players.
protocol TVPlayer: AnyObject {
    var device: TVDevice { get }
    var onStatus: ((PlaybackStatus) -> Void)? { get set }
    var onDisconnect: ((String?) -> Void)? { get set }
    func connect() async throws
    func load(_ media: CastMedia) async throws
    func play()
    func pause()
    func seek(to seconds: Double)
    func setVolume(_ level: Double)
    func stopPlayback()
    func disconnect()
    /// After a reconnect: finds what the TV is still playing so the
    /// controls work again. Returns false if nothing is playing any more.
    func resume() async -> Bool
}

extension TVPlayer {
    func resume() async -> Bool { true }
}
