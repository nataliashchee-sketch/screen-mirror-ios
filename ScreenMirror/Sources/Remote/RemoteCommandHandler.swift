import Foundation

/// Carries out remote buttons pressed in widgets and Control Center.
/// Uses the Android TV remote when possible, otherwise the casting connection.
@MainActor
enum RemoteCommandHandler {
    static func handle(_ name: String) async {
        guard let command = RemoteCommand(rawValue: name) else { return }
        let remote = AndroidTVRemote.shared
        let available = CastManager.current?.discovery.remoteCapable ?? [:]
        if await remote.ensureConnected(available) {
            remote.press(key(for: command))
            return
        }
        // No paired Android TV: control what the app is casting.
        guard let cast = CastManager.current, cast.isConnected else { return }
        switch command {
        case .playPause: cast.togglePlayPause()
        case .volumeUp: cast.setVolume(min(1, cast.playback.volume + 0.1))
        case .volumeDown: cast.setVolume(max(0, cast.playback.volume - 0.1))
        case .mute: cast.setVolume(0)
        case .home, .power: break
        }
    }

    static func key(for command: RemoteCommand) -> AndroidTVRemote.Key {
        switch command {
        case .playPause: return .playPause
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .mute: return .mute
        case .home: return .home
        case .power: return .power
        }
    }
}
