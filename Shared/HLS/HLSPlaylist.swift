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

    public init(windowSize: Int = 6) {
        self.windowSize = windowSize
    }

    public var segmentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return segments.count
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
        if segments.count > windowSize {
            segments.removeFirst(segments.count - windowSize)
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
        guard initSegment != nil, segments.count >= 2 else { return nil }
        return HLSSegmentStore.render(segments: segments)
    }

    static func render(segments: [Segment]) -> String {
        let target = Int((segments.map(\.duration).max() ?? 1).rounded(.up))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(max(target, 1))",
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
