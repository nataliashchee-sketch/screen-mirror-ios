import Foundation
import Observation
import SwiftUI

/// All user preferences, saved in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
        var title: LocalizedStringKey {
            switch self {
            case .system: return "Automatic"
            case .light: return "Light"
            case .dark: return "Dark"
            }
        }
    }

    enum Accent: String, CaseIterable, Identifiable {
        case blue, indigo, purple, pink, red, orange, yellow, green, mint, teal, graphite
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .blue: return .blue
            case .indigo: return .indigo
            case .purple: return .purple
            case .pink: return .pink
            case .red: return .red
            case .orange: return .orange
            case .yellow: return .yellow
            case .green: return .green
            case .mint: return .mint
            case .teal: return .teal
            case .graphite: return .gray
            }
        }
    }

    private let defaults: UserDefaults

    static let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if AppSettings.isUITesting && defaults == .standard {
            defaults.set(ProcessInfo.processInfo.arguments.contains("-skipOnboarding"), forKey: "hasOnboarded")
        }
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        accent = Accent(rawValue: defaults.string(forKey: "accent") ?? "") ?? .blue
        hapticsEnabled = defaults.object(forKey: "haptics") as? Bool ?? true
        soundsEnabled = defaults.object(forKey: "sounds") as? Bool ?? false
        quality = StreamQuality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .balanced
        mirrorAudio = defaults.object(forKey: "mirrorAudio") as? Bool ?? true
        autoReconnect = defaults.object(forKey: "autoReconnect") as? Bool ?? true
        keepScreenAwake = defaults.object(forKey: "keepScreenAwake") as? Bool ?? true
        slideshowInterval = defaults.object(forKey: "slideshowInterval") as? Int ?? 5
        slideshowShuffle = defaults.object(forKey: "slideshowShuffle") as? Bool ?? false
        slideshowLoop = defaults.object(forKey: "slideshowLoop") as? Bool ?? true
        defaultSleepMinutes = defaults.object(forKey: "defaultSleepMinutes") as? Int ?? 0
        privacyReminder = defaults.object(forKey: "privacyReminder") as? Bool ?? true
        showTips = defaults.object(forKey: "showTips") as? Bool ?? true
        analyticsEnabled = defaults.object(forKey: "analytics") as? Bool ?? true
        hasOnboarded = defaults.bool(forKey: "hasOnboarded")
        lastDeviceID = defaults.string(forKey: "lastDeviceID")
        reduceMotion = defaults.object(forKey: "reduceMotion") as? Bool ?? false
        photoMaxSize = defaults.object(forKey: "photoMaxSize") as? Int ?? 1920
        frameShowClock = defaults.object(forKey: "frameShowClock") as? Bool ?? true
        frameShowWeather = defaults.object(forKey: "frameShowWeather") as? Bool ?? true
        celsius = defaults.object(forKey: "celsius") as? Bool ?? (Locale.current.measurementSystem != .us)
        videoCompatibility = defaults.object(forKey: "videoCompatibility") as? Bool ?? false
    }

    var videoCompatibility: Bool { didSet { defaults.set(videoCompatibility, forKey: "videoCompatibility") } }

    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    var accent: Accent { didSet { defaults.set(accent.rawValue, forKey: "accent") } }
    var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "haptics") } }
    var soundsEnabled: Bool { didSet { defaults.set(soundsEnabled, forKey: "sounds") } }
    var quality: StreamQuality { didSet { defaults.set(quality.rawValue, forKey: "quality") } }
    var mirrorAudio: Bool { didSet { defaults.set(mirrorAudio, forKey: "mirrorAudio") } }
    var autoReconnect: Bool { didSet { defaults.set(autoReconnect, forKey: "autoReconnect") } }
    var keepScreenAwake: Bool { didSet { defaults.set(keepScreenAwake, forKey: "keepScreenAwake") } }
    var slideshowInterval: Int { didSet { defaults.set(slideshowInterval, forKey: "slideshowInterval") } }
    var slideshowShuffle: Bool { didSet { defaults.set(slideshowShuffle, forKey: "slideshowShuffle") } }
    var slideshowLoop: Bool { didSet { defaults.set(slideshowLoop, forKey: "slideshowLoop") } }
    var defaultSleepMinutes: Int { didSet { defaults.set(defaultSleepMinutes, forKey: "defaultSleepMinutes") } }
    var privacyReminder: Bool { didSet { defaults.set(privacyReminder, forKey: "privacyReminder") } }
    var showTips: Bool { didSet { defaults.set(showTips, forKey: "showTips") } }
    var analyticsEnabled: Bool {
        didSet {
            defaults.set(analyticsEnabled, forKey: "analytics")
            AppAnalytics.setEnabled(analyticsEnabled)
        }
    }
    var hasOnboarded: Bool { didSet { defaults.set(hasOnboarded, forKey: "hasOnboarded") } }
    var lastDeviceID: String? { didSet { defaults.set(lastDeviceID, forKey: "lastDeviceID") } }
    var reduceMotion: Bool { didSet { defaults.set(reduceMotion, forKey: "reduceMotion") } }
    var photoMaxSize: Int { didSet { defaults.set(photoMaxSize, forKey: "photoMaxSize") } }
    var frameShowClock: Bool { didSet { defaults.set(frameShowClock, forKey: "frameShowClock") } }
    var frameShowWeather: Bool { didSet { defaults.set(frameShowWeather, forKey: "frameShowWeather") } }
    var celsius: Bool { didSet { defaults.set(celsius, forKey: "celsius") } }

    func resetAll() {
        for key in ["appearance", "accent", "haptics", "sounds", "quality", "mirrorAudio", "autoReconnect", "keepScreenAwake",
                    "slideshowInterval", "slideshowShuffle", "slideshowLoop", "defaultSleepMinutes", "privacyReminder",
                    "showTips", "analytics", "reduceMotion", "photoMaxSize", "frameShowClock", "frameShowWeather", "celsius", "videoCompatibility"] {
            defaults.removeObject(forKey: key)
        }
        let fresh = AppSettings(defaults: defaults)
        appearance = fresh.appearance; accent = fresh.accent; hapticsEnabled = fresh.hapticsEnabled
        soundsEnabled = fresh.soundsEnabled; quality = fresh.quality; mirrorAudio = fresh.mirrorAudio
        autoReconnect = fresh.autoReconnect; keepScreenAwake = fresh.keepScreenAwake
        slideshowInterval = fresh.slideshowInterval; slideshowShuffle = fresh.slideshowShuffle
        slideshowLoop = fresh.slideshowLoop; defaultSleepMinutes = fresh.defaultSleepMinutes
        privacyReminder = fresh.privacyReminder; showTips = fresh.showTips; analyticsEnabled = fresh.analyticsEnabled
        reduceMotion = fresh.reduceMotion; photoMaxSize = fresh.photoMaxSize
        frameShowClock = fresh.frameShowClock; frameShowWeather = fresh.frameShowWeather; celsius = fresh.celsius
        videoCompatibility = fresh.videoCompatibility
    }
}
