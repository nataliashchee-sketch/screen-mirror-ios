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
    private let extraRetained = 2
    private let targetDuration: Int
    /// Newest segment a TV has asked for, and when (to spot a TV that fell behind).
    private var lastRequested = -1

    /// - Parameters:
    ///   - windowSize: segments listed in the playlist. Kept small so the TV
    ///     starts close to "now" and can't drift far behind.
    ///   - minimumSegments: segments needed before the playlist is served, so
    ///     the TV starts with a small buffer instead of stalling right away.
    ///   - targetDuration: the playlist's target duration in whole seconds.
    ///     It never changes while the stream runs (players stall if it does).
    public init(windowSize: Int = 6, minimumSegments: Int = 3, targetDuration: Int = 1) {
        self.windowSize = windowSize
        self.minimumSegments = max(1, minimumSegments)
        self.targetDuration = max(1, targetDuration)
    }

    /// Sequence number of the newest segment, or -1.
    public var newestSequence: Int {
        lock.lock(); defer { lock.unlock() }
        return segments.last?.sequence ?? -1
    }

    /// Sequence number of the newest segment a TV downloaded, or -1.
    public var lastRequestedSequence: Int {
        lock.lock(); defer { lock.unlock() }
        return lastRequested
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
        lastRequested = -1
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
        guard let data = segments.first(where: { $0.sequence == sequence })?.data else { return nil }
        lastRequested = max(lastRequested, sequence)
        return data
    }

    /// Builds the live playlist. Returns nil until there is something to play.
    public func playlist() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard initSegment != nil, segments.count >= minimumSegments else { return nil }
        return HLSSegmentStore.render(segments: Array(segments.suffix(windowSize)), targetDuration: targetDuration)
    }

    static func render(segments: [Segment], targetDuration: Int) -> String {
        // Segments are about half a second, so a 1-second target is always
        // valid and lets the TV play close to real time.
        let target = targetDuration
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:\(segments.first?.sequence ?? 0)",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            // Start about 2 seconds before "now" instead of at the oldest segment.
            "#EXT-X-START:TIME-OFFSET=-2.0",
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
