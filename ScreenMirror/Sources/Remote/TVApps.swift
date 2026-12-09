import SwiftUI

/// Popular apps that the remote can open on Android TV / Google TV in one tap.
/// Links are the ones Android TV understands: a web address the app claims,
/// or "market://launch?id=<package>" which opens an installed app.
struct TVApp: Identifiable, Hashable {
    let id: String
    let name: String
    let symbol: String
    let color: Color
    let link: String
    /// Music apps also appear in the Music screen.
    var isMusic = false

    static let youtube = TVApp(id: "youtube", name: "YouTube", symbol: "play.rectangle.fill", color: Color(red: 1, green: 0, blue: 0), link: "https://www.youtube.com")
    static let netflix = TVApp(id: "netflix", name: "Netflix", symbol: "n.square.fill", color: Color(red: 0.9, green: 0.04, blue: 0.08), link: "https://www.netflix.com/title")
    static let primeVideo = TVApp(id: "prime", name: "Prime Video", symbol: "play.tv.fill", color: Color(red: 0, green: 0.66, blue: 0.88), link: "https://app.primevideo.com")
    static let disney = TVApp(id: "disney", name: "Disney+", symbol: "sparkles.tv.fill", color: Color(red: 0.07, green: 0.2, blue: 0.5), link: "https://www.disneyplus.com")
    static let appleTV = TVApp(id: "appletv", name: "Apple TV", symbol: "appletv.fill", color: Color(white: 0.15), link: "market://launch?id=com.apple.atve.androidtv.appletv")
    static let megogo = TVApp(id: "megogo", name: "MEGOGO", symbol: "film.stack.fill", color: Color(red: 0.35, green: 0.2, blue: 0.85), link: "market://launch?id=com.megogo.application")
    static let twitch = TVApp(id: "twitch", name: "Twitch", symbol: "gamecontroller.fill", color: Color(red: 0.57, green: 0.27, blue: 1), link: "market://launch?id=tv.twitch.android.app")
    static let spotify = TVApp(id: "spotify", name: "Spotify", symbol: "dot.radiowaves.right", color: Color(red: 0.11, green: 0.73, blue: 0.33), link: "market://launch?id=com.spotify.tv.android", isMusic: true)
    static let youtubeMusic = TVApp(id: "ytmusic", name: "YouTube Music", symbol: "music.note", color: Color(red: 0.85, green: 0, blue: 0.1), link: "market://launch?id=com.google.android.youtube.tvmusic", isMusic: true)
    static let playStore = TVApp(id: "play", name: "Google Play", symbol: "bag.fill", color: Color(red: 0.0, green: 0.6, blue: 0.4), link: "market://launch?id=com.android.vending")

    static let all: [TVApp] = [.youtube, .netflix, .primeVideo, .disney, .megogo, .appleTV, .spotify, .youtubeMusic, .twitch, .playStore]
    static let music: [TVApp] = all.filter(\.isMusic)
}

/// A tile that opens an app on the TV.
struct TVAppTile: View {
    let app: TVApp
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: app.symbol)
                    .font(.system(size: compact ? 20 : 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: compact ? 48 : 58, height: compact ? 48 : 58)
                    .background(app.color.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: app.color.opacity(0.35), radius: 6, y: 3)
                Text(app.name)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tvapp.\(app.id)")
    }
}

/// Opens TV apps through the remote. Connects to an already paired TV by
/// itself; if no TV is paired yet, it shows the remote so the person can pair.
@MainActor
@Observable
final class TVAppLauncher {
    var showPairing = false
    var message: String?
    private(set) var busyApp: String?

    func open(_ app: TVApp, cast: CastManager) async {
        let remote = AndroidTVRemote.shared
        busyApp = app.id
        defer { busyApp = nil }
        if remote.phase != .connected {
            await remote.connectToKnownTV(cast.discovery.remoteCapable, preferring: cast.device?.name)
        }
        guard remote.phase == .connected else {
            showPairing = true
            return
        }
        remote.openApp(app)
        message = String(localized: "Opening \(app.name) on the TV…")
        AppAnalytics.log("tv_app_opened", ["app": app.id])
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            self.message = nil
        }
    }

    func isBusy(_ app: TVApp) -> Bool { busyApp == app.id }
}
