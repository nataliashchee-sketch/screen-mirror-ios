import AppIntents
import Foundation

/// Siri and Shortcuts actions.
struct StartMirroringIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Screen Mirroring"
    static let description = IntentDescription("Opens Screen Mirroring so you can show your screen on the TV.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Router.shared.open(.mirror)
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
        AppShortcut(intent: StartMirroringIntent(), phrases: [
            "Mirror my screen with \(.applicationName)",
            "Start \(.applicationName)",
            "Show my iPhone on TV with \(.applicationName)"
        ], shortTitle: "Mirror Screen", systemImageName: "rectangle.on.rectangle")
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
