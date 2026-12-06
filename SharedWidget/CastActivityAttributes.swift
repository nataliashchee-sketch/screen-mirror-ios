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
    case mirror, photos, videos, camera, documents, music, browser, party, frame, remote

    var url: URL { URL(string: "screenmirror://\(rawValue)")! }
}
