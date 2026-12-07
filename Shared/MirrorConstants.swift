import Foundation

/// Values shared by the app and the screen broadcast extension.
public enum MirrorConstants {
    /// Port of the live stream server inside the broadcast extension.
    public static let streamPort: UInt16 = 8899
    /// Port of the media server inside the app (photos, videos).
    public static let mediaPort: UInt16 = 8898
    public static let playlistPath = "/live.m3u8"
    public static let configPath = "/config"
    public static let statusPath = "/status"
    public static let stopPath = "/stop"
}

/// Streaming quality. The raw value is sent to the broadcast extension.
public enum StreamQuality: String, CaseIterable, Codable, Identifiable {
    case saver
    case balanced
    case high

    public var id: String { rawValue }

    /// Longest side of the video in pixels.
    public var maxDimension: Int {
        switch self {
        case .saver: return 960
        case .balanced: return 1280
        case .high: return 1920
        }
    }

    public var bitrate: Int {
        switch self {
        case .saver: return 1_500_000
        case .balanced: return 3_000_000
        case .high: return 6_000_000
        }
    }

    public var frameRate: Int {
        switch self {
        case .saver: return 24
        case .balanced: return 30
        case .high: return 30
        }
    }
}

/// Settings the app sends to the broadcast extension when mirroring starts.
public struct MirrorConfig: Codable, Equatable {
    public var quality: StreamQuality
    public var includeAudio: Bool
    /// Minutes until the broadcast stops by itself. 0 = never.
    public var sleepTimerMinutes: Int

    public init(quality: StreamQuality = .balanced, includeAudio: Bool = true, sleepTimerMinutes: Int = 0) {
        self.quality = quality
        self.includeAudio = includeAudio
        self.sleepTimerMinutes = sleepTimerMinutes
    }
}

/// Status the broadcast extension reports to the app.
public struct MirrorStatus: Codable, Equatable {
    public var isStreaming: Bool
    public var segmentCount: Int
    public var configured: Bool
    /// Newest segment made on the iPhone.
    public var newestSequence: Int?
    /// Newest segment the TV downloaded. Far below `newestSequence` = the TV fell behind.
    public var requestedSequence: Int?
    /// Frames skipped because the iPhone was busy (diagnostics).
    public var droppedFrames: Int?

    public init(isStreaming: Bool, segmentCount: Int, configured: Bool,
                newestSequence: Int? = nil, requestedSequence: Int? = nil, droppedFrames: Int? = nil) {
        self.isStreaming = isStreaming
        self.segmentCount = segmentCount
        self.configured = configured
        self.newestSequence = newestSequence
        self.requestedSequence = requestedSequence
        self.droppedFrames = droppedFrames
    }

    /// How many segments the TV is behind, once it has started downloading.
    public var tvLagSegments: Int? {
        guard let newest = newestSequence, let requested = requestedSequence, requested >= 0, newest >= 0 else { return nil }
        return max(0, newest - requested)
    }
}
