import AVFoundation
import Foundation
import UIKit

/// A short in-memory log of what happened while casting. The person can send
/// it from Settings when something goes wrong. It holds no photos, names or addresses.
final class DiagnosticsLog {
    static let shared = DiagnosticsLog()

    private let lock = NSLock()
    private var lines: [String] = []
    private let limit = 300
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    func add(_ text: String) {
        let line = "\(formatter.string(from: Date())) \(text)"
        lock.lock()
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        lock.unlock()
        #if DEBUG
        print("[diag]", line)
        #endif
    }

    /// The text that is shared: app and device info, then the log.
    @MainActor func report() -> String {
        lock.lock(); let copy = lines; lock.unlock()
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        var header = [
            "Screen Mirror \(version)",
            "iOS \(UIDevice.current.systemVersion), \(Self.modelIdentifier())",
            "Language: \(Locale.preferredLanguages.first ?? "?")"
        ]
        header.append("Quality: \(AppSettings.shared.quality.rawValue), compatibility: \(AppSettings.shared.videoCompatibility)")
        return (header + ["---"] + copy).joined(separator: "\n")
    }

    static func modelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}

/// Keeps the app running in the background while the TV plays something
/// served by the iPhone (videos, music, guest photos). Without it iOS pauses
/// the app a few seconds after the screen locks and the TV stops.
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()
    private var player: AVAudioPlayer?

    var isActive: Bool { player?.isPlaying == true }

    func setActive(_ active: Bool) {
        if active == isActive { return }
        if active {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, options: [.mixWithOthers])
                try session.setActive(true)
                let player = try AVAudioPlayer(data: Self.silentWAV())
                player.numberOfLoops = -1
                player.volume = 0
                player.play()
                self.player = player
                DiagnosticsLog.shared.add("background: on")
            } catch {
                DiagnosticsLog.shared.add("background: failed \(error.localizedDescription)")
            }
        } else {
            player?.stop()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            DiagnosticsLog.shared.add("background: off")
        }
    }

    /// One second of silent 8 kHz mono 16-bit audio.
    static func silentWAV() -> Data {
        let sampleRate: UInt32 = 8_000
        let dataSize = sampleRate * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
