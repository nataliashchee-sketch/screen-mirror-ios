import ActivityKit
import Foundation
import Observation

/// Opens screens from widgets, Siri, Control Center and links.
@MainActor
@Observable
final class Router {
    static let shared = Router()
    var pending: DeepLink?
    var selectedTab = 0

    func open(_ link: DeepLink) {
        selectedTab = 0
        pending = link
    }

    func handle(_ url: URL) {
        guard url.scheme == "screenmirror", let host = url.host(), let link = DeepLink(rawValue: host) else { return }
        open(link)
    }
}

/// Starts, updates and ends the Live Activity.
@MainActor
enum LiveActivityController {
    private static var activity: Activity<CastActivityAttributes>?

    static func update(deviceName: String?, title: String?, symbol: String, isPlaying: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard let deviceName, let title else {
            end()
            return
        }
        if let activity, activity.attributes.deviceName == deviceName {
            let state = CastActivityAttributes.ContentState(title: title, symbol: symbol, isPlaying: isPlaying, startedAt: activity.content.state.startedAt)
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        end()
        let state = CastActivityAttributes.ContentState(title: title, symbol: symbol, isPlaying: isPlaying, startedAt: Date())
        activity = try? Activity.request(attributes: CastActivityAttributes(deviceName: deviceName), content: ActivityContent(state: state, staleDate: nil))
    }

    /// Ends ours and any left over from an earlier run of the app.
    static func end() {
        activity = nil
        for leftover in Activity<CastActivityAttributes>.activities {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
