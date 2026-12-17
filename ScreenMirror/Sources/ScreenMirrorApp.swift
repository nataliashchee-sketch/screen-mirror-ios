import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppAnalytics.configureIfPossible(enabled: UserDefaults.standard.object(forKey: "analytics") as? Bool ?? true)
        RemoteIntentBridge.handle = { name in
            await RemoteCommandHandler.handle(name)
        }
        return true
    }
}

@main
struct ScreenMirrorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings = AppSettings.shared
    @State private var cast = CastManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(cast)
                .tint(settings.accent.color)
                .preferredColorScheme(settings.appearance.colorScheme)
                .transaction { if settings.reduceMotion { $0.animation = nil } }
                .environment(Router.shared)
                .onOpenURL { Router.shared.handle($0) }
                .onAppear {
                    // Nothing plays right after launch: clear an old Lock Screen activity.
                    if cast.activity == .none { LiveActivityController.end() }
                    MediaServer.shared.startIfNeeded()
                    cast.startDiscovery()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        cast.startDiscovery()
                        cast.reconnectIfNeeded()
                    }
                    UIApplication.shared.isIdleTimerDisabled = phase == .active && settings.keepScreenAwake && cast.activity != .none
                }
                .onChange(of: cast.activity) { _, activity in
                    UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake && activity != .none
                }
        }
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if settings.hasOnboarded {
            MainTabView()
                .transition(.opacity)
        } else {
            OnboardingView()
                .transition(.opacity)
        }
    }
}

struct MainTabView: View {
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.selectedTab) {
            HomeView()
                .tabItem { Label("Cast", systemImage: "tv.badge.wifi") }
                .tag(0)
            GuideView()
                .tabItem { Label("Guide", systemImage: "book.pages") }
                .tag(1)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(2)
        }
        .onChange(of: router.selectedTab) { _, _ in Feedback.selection() }
    }
}
