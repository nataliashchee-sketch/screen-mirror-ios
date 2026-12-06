import FirebaseAnalytics
import FirebaseCore
import FirebaseCrashlytics
import Foundation

/// Thin wrapper over Firebase so the app works without GoogleService-Info.plist
/// (for example in unit tests).
enum AppAnalytics {
    static var isConfigured: Bool { FirebaseApp.app() != nil }

    static func configureIfPossible(enabled: Bool) {
        guard FirebaseApp.app() == nil,
              Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              !ProcessInfo.processInfo.arguments.contains("-uiTesting") else { return }
        FirebaseApp.configure()
        setEnabled(enabled)
    }

    static func setEnabled(_ enabled: Bool) {
        guard isConfigured else { return }
        FirebaseAnalytics.Analytics.setAnalyticsCollectionEnabled(enabled)
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(enabled)
    }

    static func log(_ event: String, _ parameters: [String: Any]? = nil) {
        guard isConfigured else { return }
        FirebaseAnalytics.Analytics.logEvent(event, parameters: parameters)
    }
}
