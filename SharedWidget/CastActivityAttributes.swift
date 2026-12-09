import ActivityKit
import AppIntents
import Foundation

/// Live Activity shown on the Lock Screen and in the Dynamic Island while casting.
struct CastActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var symbol: String
        var isPlaying: Bool
        var startedAt: Date
    }

    var deviceName: String
}

/// Lets intents reach the running app.
enum CastIntentBridge {
    nonisolated(unsafe) static var stopCasting: (() -> Void)?
}

/// Stops whatever is on the TV. Runs inside the app, also from the Live Activity button.
struct StopCastingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Casting"
    static let description = IntentDescription("Stops what is playing on the TV.")

    init() {}

    func perform() async throws -> some IntentResult {
        await MainActor.run { CastIntentBridge.stopCasting?() }
        return .result()
    }
}

enum DeepLink: String, CaseIterable {
    case photos, videos, documents, music, browser, party, frame, remote

    var url: URL { URL(string: "screenmirror://\(rawValue)")! }
}

// MARK: - Remote buttons for widgets and Control Center

/// Remote buttons that work without opening the app.
enum RemoteCommand: String, AppEnum {
    case playPause, volumeUp, volumeDown, mute, home, power

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV Button"
    static let caseDisplayRepresentations: [RemoteCommand: DisplayRepresentation] = [
        .playPause: "Play/Pause",
        .volumeUp: "Volume Up",
        .volumeDown: "Volume Down",
        .mute: "Mute",
        .home: "Home",
        .power: "Power"
    ]

    var symbol: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .volumeUp: return "speaker.plus.fill"
        case .volumeDown: return "speaker.minus.fill"
        case .mute: return "speaker.slash.fill"
        case .home: return "house.fill"
        case .power: return "power"
        }
    }
}

/// Lets widget buttons reach the running app.
enum RemoteIntentBridge {
    nonisolated(unsafe) static var handle: ((String) async -> Void)?
}

/// Presses a TV remote button. Runs inside the app (started in the
/// background if needed), which keeps the connection to the TV.
struct TVRemoteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Press TV Button"
    static let description = IntentDescription("Presses a button on the TV remote without opening the app.")

    @Parameter(title: "Button")
    var command: RemoteCommand

    init() {}

    init(command: RemoteCommand) {
        self.command = command
    }

    func perform() async throws -> some IntentResult {
        await RemoteIntentBridge.handle?(command.rawValue)
        return .result()
    }
}
