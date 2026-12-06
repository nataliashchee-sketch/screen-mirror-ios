import AudioToolbox
import UIKit

/// Haptics and sounds, respecting the user's settings.
@MainActor
enum Feedback {
    static func tap() {
        guard AppSettings.shared.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        sound(1104)
    }

    static func selection() {
        guard AppSettings.shared.hapticsEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        if AppSettings.shared.hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        sound(1407)
    }

    static func error() {
        if AppSettings.shared.hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        sound(1073)
    }

    private static func sound(_ id: SystemSoundID) {
        guard AppSettings.shared.soundsEnabled else { return }
        AudioServicesPlaySystemSound(id)
    }
}
