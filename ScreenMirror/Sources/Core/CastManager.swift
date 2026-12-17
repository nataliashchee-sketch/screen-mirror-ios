import Foundation
import Observation
import UIKit

/// The one place that knows which TV is connected and what it plays.
@MainActor
@Observable
final class CastManager {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case failed(String)
    }

    enum Activity: Equatable {
        case none
        case photo(String)
        case video(String)
        case audio(String)
        case document(String)
        case web(String)
        case frame
    }

    let discovery = DeviceDiscovery()
    private(set) var device: TVDevice?
    private(set) var connection: ConnectionState = .disconnected
    private(set) var playback = PlaybackStatus()
    private(set) var activity: Activity = .none {
        didSet {
            if activity != oldValue {
                refreshLiveActivity()
                updateBackgroundKeeper()
                DiagnosticsLog.shared.add("activity: \(activity)")
            }
        }
    }
    /// Set by party mode, which needs the iPhone awake even when nothing plays.
    var keepsAppAwake = false {
        didSet { updateBackgroundKeeper() }
    }
    private(set) var lastError: String?
    private(set) var sleepTimerEnd: Date?

    private var player: TVPlayer?
    private var sleepTask: Task<Void, Never>?
    private var autoReconnectTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var lastMedia: CastMedia?

    var isConnected: Bool { connection == .connected }

    /// The app's casting connection, for widget buttons.
    nonisolated(unsafe) static weak var current: CastManager?

    init() {
        CastManager.current = self
        CastIntentBridge.stopCasting = { [weak self] in
            Task { @MainActor in self?.stopCasting() }
        }
    }

    private func refreshLiveActivity() {
        let title: String?
        let symbol: String
        switch activity {
        case .none: title = nil; symbol = "tv"
        case .photo(let name): title = name; symbol = "photo"
        case .video(let name): title = name; symbol = "play.rectangle.fill"
        case .audio(let name): title = name; symbol = "music.note"
        case .document(let name): title = name; symbol = "doc.richtext"
        case .web(let name): title = name; symbol = "safari"
        case .frame: title = String(localized: "Photo Frame"); symbol = "photo.artframe"
        }
        LiveActivityController.update(deviceName: title == nil ? nil : device?.name, title: title, symbol: symbol, isPlaying: true)
    }

    // MARK: Devices

    func startDiscovery() {
        // UI tests run without network discovery (no permission prompts).
        if AppSettings.isScreenshotMode { showDemoTV(); return }
        guard !AppSettings.isUITesting else { return }
        discovery.start()
        scheduleAutoReconnect()
    }

    /// A pretend connected TV for App Store screenshots.
    private func showDemoTV() {
        let names = ["uk": "Телевізор у вітальні", "ru": "Телевизор в гостиной"]
        let name = names[Locale.current.language.languageCode?.identifier ?? ""] ?? "Living Room TV"
        device = TVDevice(id: "demo", name: name, model: "Google TV", kind: .chromecast, endpoint: nil, controlURL: nil)
        connection = .connected
        AndroidTVRemote.shared.showDemo(name: name)
    }

    func connect(to device: TVDevice) async {
        if self.device == device, isConnected { return }
        disconnect(stopTV: false)
        self.device = device
        connection = .connecting(device.name)
        DiagnosticsLog.shared.add("connect: \(device.kind.rawValue)")
        if let error = await openPlayer(for: device, restoring: false) {
            guard self.device == device, player == nil else { return }
            DiagnosticsLog.shared.add("connect failed: \(error)")
            connection = .failed(error)
            Feedback.error()
            return
        }
        AppSettings.shared.lastDeviceID = device.id
        UserDefaults.standard.set(device.name, forKey: "lastDeviceName")
        Feedback.success()
        AppAnalytics.log("tv_connected", ["kind": device.kind.rawValue])
    }

    /// Opens a connection to the TV. Returns an error message, or nil when connected.
    /// With `restoring`, picks up what the TV is still playing after a dropped connection.
    private func openPlayer(for device: TVDevice, restoring: Bool) async -> String? {
        let player: TVPlayer = device.kind == .chromecast ? ChromecastPlayer(device: device) : DLNAPlayer(device: device)
        player.onStatus = { [weak self, weak player] status in
            guard let self, let player, self.player === player else { return }
            self.playback = status
            self.endActivityIfFinished(status)
        }
        player.onDisconnect = { [weak self, weak player] reason in
            guard let self, let player, self.player === player else { return }
            self.player = nil
            // The Wi-Fi dropped for a moment or the iPhone slept: stay with
            // this TV and keep the controls, and quietly connect again.
            if let device = self.device {
                self.recover(device: device, reason: reason)
            } else {
                self.connection = .disconnected
                self.activity = .none
                self.playback = PlaybackStatus()
            }
        }
        do {
            try await player.connect()
        } catch {
            player.disconnect()
            return error.localizedDescription
        }
        guard self.device == device, self.player == nil else {
            // The person picked another TV or disconnected meanwhile.
            player.disconnect()
            return String(localized: "The TV is not connected.")
        }
        self.player = player
        connection = .connected
        if restoring, activity != .none {
            let stillPlaying = await player.resume()
            DiagnosticsLog.shared.add("reconnected, still playing: \(stillPlaying)")
            if !stillPlaying, self.player === player {
                activity = .none
                playback = PlaybackStatus()
            }
        }
        return nil
    }

    /// Keeps trying to get back to the TV for about two minutes.
    private func recover(device: TVDevice, reason: String?) {
        reconnectTask?.cancel()
        connection = .connecting(device.name)
        DiagnosticsLog.shared.add("connection lost: \(reason ?? "closed"), reconnecting")
        reconnectTask = Task { [weak self] in
            let delays: [Double] = [0.5, 1, 2, 3, 4, 5, 5, 8, 8, 10, 10, 15, 15, 20, 20]
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.device == device, self.player == nil else { return }
                let current = self.discovery.device(withID: device.id) ?? device
                if await self.openPlayer(for: current, restoring: true) == nil { return }
            }
            guard let self, !Task.isCancelled, self.device == device, self.player == nil else { return }
            DiagnosticsLog.shared.add("reconnect gave up")
            self.connection = .failed(reason ?? String(localized: "The TV is not connected."))
            self.activity = .none
            self.playback = PlaybackStatus()
        }
    }

    /// Back in the app: connect to the TV again if the connection dropped meanwhile.
    func reconnectIfNeeded() {
        guard let device, player == nil, !AppSettings.isScreenshotMode else { return }
        if case .failed = connection { recover(device: device, reason: nil) }
    }

    var isReconnecting: Bool {
        if case .connecting = connection, player == nil, reconnectTask != nil, activity != .none { return true }
        return false
    }

    func disconnect(stopTV: Bool = true) {
        reconnectTask?.cancel()
        reconnectTask = nil
        if stopTV { player?.stopPlayback() }
        player?.disconnect()
        player = nil
        if device != nil { connection = .disconnected }
        activity = .none
        playback = PlaybackStatus()
        cancelSleepTimer()
    }

    /// Re-connects to the last used TV as soon as it shows up.
    private func scheduleAutoReconnect() {
        guard AppSettings.shared.autoReconnect, let lastID = AppSettings.shared.lastDeviceID else { return }
        autoReconnectTask?.cancel()
        autoReconnectTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.isConnected || self.connection != .disconnected && self.device != nil { return }
                let lastName = UserDefaults.standard.string(forKey: "lastDeviceName")
                if let device = self.discovery.device(withID: lastID)
                    ?? self.discovery.devices.first(where: { $0.name == lastName }) {
                    await self.connect(to: device)
                    // Get the remote ready too, without asking to pair.
                    await AndroidTVRemote.shared.connectToKnownTV(self.discovery.remoteCapable, preferring: device.name, allowPairing: false)
                    return
                }
            }
        }
    }

    // MARK: Playback

    /// Sends media to the connected TV. Returns false and sets `lastError` on failure.
    @discardableResult
    func cast(_ media: CastMedia, as activity: Activity) async -> Bool {
        guard let player, isConnected else {
            lastError = String(localized: "Connect to a TV first.")
            return false
        }
        DiagnosticsLog.shared.add("cast: \(media.contentType) live=\(media.isLive)")
        // Live streams sometimes need a moment before the TV accepts them: try a few times.
        let attempts = media.isLive ? 2 : 1
        for attempt in 1...attempts {
            do {
                try await player.load(media)
                self.activity = activity
                lastMedia = media
                lastError = nil
                DiagnosticsLog.shared.add("cast ok (attempt \(attempt))")
                return true
            } catch {
                DiagnosticsLog.shared.add("cast attempt \(attempt) failed: \(error.localizedDescription)")
                if case CastError.notConnected = error { break }
                if attempt < attempts { try? await Task.sleep(for: .milliseconds(1500)) }
            }
        }
        do {
            try await player.load(media)
            self.activity = activity
            lastMedia = media
            lastError = nil
            return true
        } catch {
            if let device, case CastError.notConnected = error {
                // The TV closed the connection: connect again once and retry.
                await connect(to: device)
                if let player = self.player, (try? await player.load(media)) != nil {
                    self.activity = activity
                    lastMedia = media
                    return true
                }
            }
            lastError = error.localizedDescription
            Feedback.error()
            return false
        }
    }

    private var endTask: Task<Void, Never>?

    /// When the TV stops playing for good, clear "now playing" and the
    /// Lock Screen activity. Waits a moment so the next song can start.
    private func endActivityIfFinished(_ status: PlaybackStatus) {
        endTask?.cancel()
        guard activity != .none, status.hasEnded else { return }
        let ended = activity
        let delay: Duration = status.idleReason == PlaybackStatus.playerClosed ? .zero : .seconds(8)
        endTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.activity == ended, self.playback.hasEnded else { return }
            DiagnosticsLog.shared.add("activity ended: \(self.playback.idleReason ?? "")")
            self.activity = .none
        }
    }

    private func updateBackgroundKeeper() {
        let needed: Bool
        switch activity {
        case .none, .photo, .document: needed = keepsAppAwake
        case .video, .audio, .web, .frame: needed = true
        }
        BackgroundKeeper.shared.setActive(needed)
    }

    func play() { player?.play(); Feedback.tap() }
    func pause() { player?.pause(); Feedback.tap() }
    func togglePlayPause() { playback.state == .playing ? pause() : play() }
    func seek(to seconds: Double) { player?.seek(to: seconds) }
    func setVolume(_ level: Double) { player?.setVolume(level); playback.volume = level }

    func stopCasting() {
        player?.stopPlayback()
        activity = .none
        playback = PlaybackStatus()
        cancelSleepTimer()
        Feedback.tap()
    }

    func clearError() { lastError = nil }

    // MARK: Sleep timer

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEnd = end
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            self?.stopCasting()
            self?.sleepTimerEnd = nil
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
    }
}
