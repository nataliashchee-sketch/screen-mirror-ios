import AppIntents
import Foundation

/// Siri and Shortcuts actions.
struct OpenRemoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Open TV Remote"
    static let description = IntentDescription("Opens the TV remote.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Router.shared.open(.remote)
        return .result()
    }
}

struct CastPhotosIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Photos on TV"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Router.shared.open(.photos)
        return .result()
    }
}

struct StartPhotoFrameIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Photo Frame"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Router.shared.open(.frame)
        return .result()
    }
}

struct ScreenMirrorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenRemoteIntent(), phrases: [
            "Open the TV remote in \(.applicationName)",
            "Start \(.applicationName)"
        ], shortTitle: "TV Remote", systemImageName: "appletvremote.gen4.fill")
        AppShortcut(intent: CastPhotosIntent(), phrases: [
            "Show photos on TV with \(.applicationName)"
        ], shortTitle: "Photos on TV", systemImageName: "photo.on.rectangle")
        AppShortcut(intent: StartPhotoFrameIntent(), phrases: [
            "Start photo frame in \(.applicationName)"
        ], shortTitle: "Photo Frame", systemImageName: "photo.artframe")
        AppShortcut(intent: StopCastingIntent(), phrases: [
            "Stop casting with \(.applicationName)"
        ], shortTitle: "Stop Casting", systemImageName: "stop.circle")
    }
}
