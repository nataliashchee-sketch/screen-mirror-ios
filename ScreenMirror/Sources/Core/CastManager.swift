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
        case mirroring
        case photo(String)
        case video(String)
        case audio(String)
        case document(String)
        case camera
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
    private var recoveryAttempts = 0
    private(set) var lastError: String?
    private(set) var sleepTimerEnd: Date?

    private var player: TVPlayer?
    private var sleepTask: Task<Void, Never>?
    private var autoReconnectTask: Task<Void, Never>?
    private var lastMedia: CastMedia?

    var isConnected: Bool { connection == .connected }

    init() {
        CastIntentBridge.stopCasting = { [weak self] in
            Task { @MainActor in self?.stopCasting() }
        }
    }

    private func refreshLiveActivity() {
        let title: String?
        let symbol: String
        switch activity {
        case .none: title = nil; symbol = "tv"
        case .mirroring: title = String(localized: "Screen Mirroring"); symbol = "rectangle.on.rectangle"
        case .photo(let name): title = name; symbol = "photo"
        case .video(let name): title = name; symbol = "play.rectangle.fill"
        case .audio(let name): title = name; symbol = "music.note"
        case .document(let name): title = name; symbol = "doc.richtext"
        case .camera: title = String(localized: "Camera"); symbol = "camera.fill"
        case .web(let name): title = name; symbol = "safari"
        case .frame: title = String(localized: "Photo Frame"); symbol = "photo.artframe"
        }
        LiveActivityController.update(deviceName: title == nil ? nil : device?.name, title: title, symbol: symbol, isPlaying: true)
    }

    // MARK: Devices

    func startDiscovery() {
        // UI tests run without network discovery (no permission prompts).
        guard !AppSettings.isUITesting else { return }
        discovery.start()
        scheduleAutoReconnect()
    }

    func connect(to device: TVDevice) async {
        if self.device == device, isConnected { return }
        disconnect(stopTV: false)
        self.device = device
        connection = .connecting(device.name)
        DiagnosticsLog.shared.add("connect: \(device.kind.rawValue)")
        let player: TVPlayer = device.kind == .chromecast ? ChromecastPlayer(device: device) : DLNAPlayer(device: device)
        player.onStatus = { [weak self] status in
            self?.playback = status
            self?.recoverIfNeeded(status)
        }
        player.onDisconnect = { [weak self, weak player] reason in
            guard let self, let player, self.player === player else { return }
            self.connection = reason == nil ? .disconnected : .failed(reason ?? "")
            self.player = nil
        }
        self.player = player
        do {
            try await player.connect()
            connection = .connected
            AppSettings.shared.lastDeviceID = device.id
            Feedback.success()
            AppAnalytics.log("tv_connected", ["kind": device.kind.rawValue])
        } catch {
            DiagnosticsLog.shared.add("connect failed: \(error.localizedDescription)")
            connection = .failed(error.localizedDescription)
            self.player = nil
            Feedback.error()
        }
    }

    func disconnect(stopTV: Bool = true) {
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
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.isConnected || self.connection != .disconnected && self.device != nil { return }
                if let device = self.discovery.device(withID: lastID) {
                    await self.connect(to: device)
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
        recoveryAttempts = 0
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

    /// When a live stream (screen or camera) stops on the TV with an error,
    /// load it again, a few times at most.
    private func recoverIfNeeded(_ status: PlaybackStatus) {
        if status.state == .playing { recoveryAttempts = 0; return }
        guard status.state == .idle, status.idleReason == "ERROR",
              activity == .mirroring || activity == .camera,
              let media = lastMedia, media.isLive, recoveryAttempts < 3, let player else { return }
        recoveryAttempts += 1
        DiagnosticsLog.shared.add("recover live stream (\(recoveryAttempts))")
        Task {
            try? await Task.sleep(for: .seconds(1))
            try? await player.load(media)
        }
    }

    private func updateBackgroundKeeper() {
        let needed: Bool
        switch activity {
        case .none, .mirroring, .photo, .document: needed = keepsAppAwake
        case .video, .audio, .camera, .web, .frame: needed = true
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
