import Foundation

/// Keeps the newest fMP4 segments of a live stream in memory and builds the
/// HLS playlist that TVs read.
public final class HLSSegmentStore {
    public struct Segment {
        public let sequence: Int
        public let duration: Double
        public let data: Data
    }

    private let lock = NSLock()
    private var initSegment: Data?
    private var segments: [Segment] = []
    private var nextSequence = 0
    private let windowSize: Int
    private let minimumSegments: Int
    /// Segments kept after they leave the playlist, for players that are a little behind.
    private let extraRetained = 4

    /// - Parameters:
    ///   - windowSize: segments listed in the playlist.
    ///   - minimumSegments: segments needed before the playlist is served, so
    ///     the TV starts with a small buffer instead of stalling right away.
    public init(windowSize: Int = 10, minimumSegments: Int = 3) {
        self.windowSize = windowSize
        self.minimumSegments = max(1, minimumSegments)
    }

    /// Segments currently listed in the playlist.
    public var segmentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return min(segments.count, windowSize)
    }

    /// True once the playlist can be served.
    public var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return initSegment != nil && segments.count >= minimumSegments
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        initSegment = nil
        segments.removeAll()
        nextSequence = 0
    }

    public func setInitialization(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        initSegment = data
    }

    public func append(_ data: Data, duration: Double) {
        lock.lock(); defer { lock.unlock() }
        segments.append(Segment(sequence: nextSequence, duration: max(duration, 0.1), data: data))
        nextSequence += 1
        let keep = windowSize + extraRetained
        if segments.count > keep {
            segments.removeFirst(segments.count - keep)
        }
    }

    public func initialization() -> Data? {
        lock.lock(); defer { lock.unlock() }
        return initSegment
    }

    public func segment(sequence: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return segments.first(where: { $0.sequence == sequence })?.data
    }

    /// Builds the live playlist. Returns nil until there is something to play.
    public func playlist() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard initSegment != nil, segments.count >= minimumSegments else { return nil }
        return HLSSegmentStore.render(segments: Array(segments.suffix(windowSize)))
    }

    static func render(segments: [Segment]) -> String {
        // The target duration must never change while the stream runs, or
        // players stall. Segments are about 1 second, so 2 is always safe.
        let target = max(2, Int((segments.map(\.duration).max() ?? 1).rounded(.up)))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:\(segments.first?.sequence ?? 0)",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MAP:URI=\"init.mp4\""
        ]
        for segment in segments {
            lines.append(String(format: "#EXTINF:%.3f,", segment.duration))
            lines.append("seg\(segment.sequence).m4s")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Extracts the sequence number from a path like "/seg12.m4s".
    public static func sequence(fromPath path: String) -> Int? {
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix("seg"), name.hasSuffix(".m4s") else { return nil }
        return Int(name.dropFirst(3).dropLast(4))
    }
}
