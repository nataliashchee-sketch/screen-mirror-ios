import AVFoundation
import CoreMedia
import CoreVideo
import UniformTypeIdentifiers

/// Encodes the screen (and app audio) into short fMP4 HLS segments.
///
/// Low delay rules:
/// - every frame is stamped with the iPhone clock at the moment it is written,
///   so the stream can never fall behind real time;
/// - if frames arrive faster than they can be encoded, only the newest waits,
///   older ones are dropped instead of queuing up;
/// - audio is kept in step with the same clock.
final class LiveStreamWriter: NSObject, AVAssetWriterDelegate {
    let store: HLSSegmentStore
    private let config: MirrorConfig
    private let queue = DispatchQueue(label: "live.writer", qos: .userInteractive)
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false
    private var lastVideoTime = CMTime.invalid
    private var lastPixelBuffer: CVPixelBuffer?
    private var repeatTimer: DispatchSourceTimer?
    private var sessionStartTime = CMTime.positiveInfinity
    private var failed = false
    /// Host clock time of the first frame; media time starts at `mediaTimeOffset`.
    private var clockOrigin: CMTime?
    private let mediaTimeOffset = CMTime(seconds: 10, preferredTimescale: 600)
    /// The newest frame waiting to be encoded (older waiting frames are dropped).
    private var pendingFrame: CVPixelBuffer?
    private var drainScheduled = false
    private let pendingLock = NSLock()
    /// Frames dropped because the encoder was busy (for the problem report).
    private(set) var droppedFrames = 0

    /// Length of one HLS segment in seconds.
    static let segmentSeconds = 0.5

    /// Repeat the last frame when the picture doesn't change (screen mirroring).
    /// Off for the camera, which sends frames all the time.
    private let repeatsFrames: Bool

    init(config: MirrorConfig, store: HLSSegmentStore, repeatsFrames: Bool = true) {
        self.config = config
        self.store = store
        self.repeatsFrames = repeatsFrames
        super.init()
    }

    var isFailed: Bool { failed }

    static func outputSize(width: Int, height: Int, maxDimension: Int) -> (Int, Int) {
        let longest = max(width, height)
        guard longest > maxDimension, longest > 0 else { return (width & ~1, height & ~1) }
        let scale = Double(maxDimension) / Double(longest)
        let w = Int((Double(width) * scale).rounded()) & ~1
        let h = Int((Double(height) * scale).rounded()) & ~1
        return (max(w, 2), max(h, 2))
    }

    private func setUp(width: Int, height: Int) {
        let writer = AVAssetWriter(contentType: UTType(AVFileType.mp4.rawValue)!)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: LiveStreamWriter.segmentSeconds, preferredTimescale: 600)
        writer.delegate = self
        let (w, h) = LiveStreamWriter.outputSize(width: width, height: height, maxDimension: config.quality.maxDimension)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: config.quality.bitrate,
                AVVideoExpectedSourceFrameRateKey: config.quality.frameRate,
                // A key frame starts every segment.
                AVVideoMaxKeyFrameIntervalKey: max(1, Int(Double(config.quality.frameRate) * LiveStreamWriter.segmentSeconds)),
                AVVideoMaxKeyFrameIntervalDurationKey: LiveStreamWriter.segmentSeconds,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        if writer.canAdd(video) { writer.add(video) }
        if config.includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: AudioTrackConverter.formatDescription)
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                audioInput = audio
            }
        }
        self.writer = writer
        self.videoInput = video
        self.adaptor = adaptor
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        appendVideo(pixelBuffer: pixelBuffer)
    }

    /// Queues a frame. Only the newest frame waits: if the encoder is still
    /// busy with an earlier one, the waiting frame is replaced, never queued.
    func appendVideo(pixelBuffer: CVPixelBuffer) {
        pendingLock.lock()
        if pendingFrame != nil { droppedFrames += 1 }
        pendingFrame = pixelBuffer
        let schedule = !drainScheduled
        drainScheduled = true
        pendingLock.unlock()
        guard schedule else { return }
        queue.async { [self] in
            pendingLock.lock()
            let frame = pendingFrame
            pendingFrame = nil
            drainScheduled = false
            pendingLock.unlock()
            guard let frame else { return }
            append(pixelBuffer: frame, at: hostNow())
            if repeatsFrames { lastPixelBuffer = frame }
            startRepeatTimerIfNeeded()
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        let arrived = hostNow()
        let sourceTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = LiveStreamWriter.audioDuration(sampleBuffer)
        queue.async { [self] in
            guard sessionStarted, audioInput != nil, writer?.status == .writing else { return }
            guard let samples = audioTrack.convert(sampleBuffer) else { return }
            let time = LiveStreamWriter.audioTime(source: sourceTime, arrived: arrived, duration: duration)
            writeAudio(samples, at: time)
        }
    }

    /// Where a piece of app audio belongs on the iPhone clock. Uses the time
    /// iOS gave it when that is plausible; otherwise the moment it arrived.
    /// This keeps sound from ever running ahead of, or far behind, the picture.
    static func audioTime(source: CMTime, arrived: CMTime, duration: CMTime) -> CMTime {
        let fallback = CMTimeSubtract(arrived, duration)
        guard source.isValid, source.isNumeric else { return fallback }
        let offset = CMTimeGetSeconds(CMTimeSubtract(arrived, source))
        return (offset >= -0.1 && offset <= 1.0) ? source : fallback
    }

    static func audioDuration(_ sampleBuffer: CMSampleBuffer) -> CMTime {
        var rate = 44_100.0
        if let description = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
           asbd.mSampleRate > 0 {
            rate = asbd.mSampleRate
        }
        return CMTime(seconds: Double(CMSampleBufferGetNumSamples(sampleBuffer)) / rate, preferredTimescale: 48_000)
    }

    private func hostNow() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }

    /// Converts iPhone clock time to stream time (starts at 10 s, never negative).
    private func mediaTime(_ host: CMTime) -> CMTime {
        let origin = clockOrigin ?? host
        if clockOrigin == nil { clockOrigin = host }
        return CMTimeAdd(CMTimeSubtract(host, origin), mediaTimeOffset)
    }

    // MARK: Continuous audio
    //
    // Apps play sound only now and then. A live stream with holes in its audio
    // makes TVs stop and buffer, so every hole is filled with silence and all
    // audio is converted to one format.

    private let audioTrack = AudioTrackConverter()
    /// Audio frames written since the session started.
    private var audioFrames: Int64 = 0

    private var audioCursor: CMTime {
        CMTimeAdd(sessionStartTime, CMTime(value: audioFrames, timescale: CMTimeScale(AudioTrackConverter.sampleRate)))
    }

    private func writeAudio(_ samples: [Int16], at hostTime: CMTime) {
        var samples = samples
        let time = mediaTime(hostTime)
        let gap = CMTimeGetSeconds(CMTimeSubtract(time, audioCursor))
        if gap > 0.03 {
            writeSilence(seconds: min(gap, 2))
        } else if gap < -0.03 {
            // Already covered by silence: drop the overlapping start.
            let overlap = Int(-gap * AudioTrackConverter.sampleRate) * AudioTrackConverter.channels
            guard overlap < samples.count else { return }
            samples.removeFirst(overlap)
        }
        appendAudioSamples(samples)
    }

    private func fillAudioGap(now hostTime: CMTime) {
        guard sessionStarted, audioInput != nil, writer?.status == .writing else { return }
        let now = mediaTime(hostTime)
        let behind = CMTimeGetSeconds(CMTimeSubtract(now, audioCursor))
        if behind > 0.25 { writeSilence(seconds: min(behind - 0.1, 2)) }
    }

    private func writeSilence(seconds: Double) {
        var remaining = Int(seconds * AudioTrackConverter.sampleRate)
        while remaining > 0 {
            let frames = min(remaining, Int(AudioTrackConverter.sampleRate / 2))
            appendAudioSamples([Int16](repeating: 0, count: frames * AudioTrackConverter.channels))
            remaining -= frames
        }
    }

    private func appendAudioSamples(_ samples: [Int16]) {
        let frames = samples.count / AudioTrackConverter.channels
        guard frames > 0 else { return }
        if let audioInput, audioInput.isReadyForMoreMediaData,
           let buffer = AudioTrackConverter.sampleBuffer(samples: samples, at: audioCursor) {
            audioInput.append(buffer)
        }
        audioFrames += Int64(frames)
    }

    private func append(pixelBuffer: CVPixelBuffer, at hostTime: CMTime) {
        guard !failed else { return }
        let time = mediaTime(hostTime)
        if writer == nil {
            setUp(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        }
        guard let writer, let videoInput, let adaptor else { return }
        if !sessionStarted {
            writer.initialSegmentStartTime = time
            guard writer.startWriting() else { failed = true; return }
            writer.startSession(atSourceTime: time)
            sessionStarted = true
            sessionStartTime = time
        }
        guard writer.status == .writing else { failed = writer.status == .failed; return }
        if lastVideoTime.isValid, time <= lastVideoTime { return }
        guard videoInput.isReadyForMoreMediaData else { return }
        if adaptor.append(pixelBuffer, withPresentationTime: time) {
            lastVideoTime = time
        }
    }

    /// ReplayKit sends frames only when the screen changes. Repeat the last
    /// frame so the live stream keeps flowing on a still screen.
    private func startRepeatTimerIfNeeded() {
        guard repeatTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = self.hostNow()
            self.fillAudioGap(now: now)
            guard let buffer = self.lastPixelBuffer, self.lastVideoTime.isValid else { return }
            if CMTimeGetSeconds(CMTimeSubtract(self.mediaTime(now), self.lastVideoTime)) > 0.09 {
                self.append(pixelBuffer: buffer, at: now)
            }
        }
        timer.resume()
        repeatTimer = timer
    }

    func finish() {
        queue.sync {
            repeatTimer?.cancel()
            repeatTimer = nil
            lastPixelBuffer = nil
            if writer?.status == .writing {
                videoInput?.markAsFinished()
                audioInput?.markAsFinished()
                writer?.finishWriting {}
            }
        }
    }

    // MARK: AVAssetWriterDelegate

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType, segmentReport: AVAssetSegmentReport?) {
        switch segmentType {
        case .initialization:
            store.setInitialization(segmentData)
        case .separable:
            let duration = segmentReport?.trackReports.first(where: { $0.mediaType == .video })?.duration
                ?? segmentReport?.trackReports.first?.duration
            let seconds = duration.map(CMTimeGetSeconds) ?? LiveStreamWriter.segmentSeconds
            store.append(segmentData, duration: seconds.isFinite && seconds > 0 ? seconds : LiveStreamWriter.segmentSeconds)
        @unknown default:
            break
        }
    }
}

/// Converts any PCM audio to 44.1 kHz stereo 16-bit and builds sample buffers.
final class AudioTrackConverter {
    static let sampleRate = 44_100.0
    static let channels = 2
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: true)!
    static let formatDescription: CMAudioFormatDescription? = {
        var asbd = format.streamDescription.pointee
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        return description
    }()

    private var converter: AVAudioConverter?

    /// Returns interleaved stereo samples, or nil if the buffer can't be read.
    func convert(_ sampleBuffer: CMSampleBuffer) -> [Int16]? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0 else { return nil }
        // ReplayKit app audio is often big-endian 16-bit, which AVAudioPCMBuffer can't hold.
        if asbd.mFormatFlags & kAudioFormatFlagIsBigEndian != 0 {
            return convertBigEndian(sampleBuffer, asbd: asbd, frames: Int(frames))
        }
        let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr else { return nil }
        return convert(input)
    }

    private func convertBigEndian(_ sampleBuffer: CMSampleBuffer, asbd: AudioStreamBasicDescription, frames: Int) -> [Int16]? {
        guard asbd.mBitsPerChannel == 16, asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let channelCount = Int(asbd.mChannelsPerFrame)
        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: asbd.mSampleRate,
                                         channels: AVAudioChannelCount(channelCount), interleaved: true),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let target = input.int16ChannelData?[0] else { return nil }
        let count = min(frames * channelCount, length / 2)
        for i in 0..<count {
            target[i] = Int16(bitPattern: UInt16(bytes[2 * i]) << 8 | UInt16(bytes[2 * i + 1]))
        }
        input.frameLength = AVAudioFrameCount(count / max(channelCount, 1))
        return convert(input)
    }

    func convert(_ input: AVAudioPCMBuffer) -> [Int16]? {
        if converter == nil || converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: Self.format)
            // Mono (the microphone) goes to both speakers.
            if input.format.channelCount == 1 { converter?.channelMap = [0, 0] }
        }
        guard let converter else { return nil }
        let ratio = Self.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let data = output.int16ChannelData else { return nil }
        let count = Int(output.frameLength) * Self.channels
        return Array(UnsafeBufferPointer(start: data[0], count: count))
    }

    static func sampleBuffer(samples: [Int16], at time: CMTime) -> CMSampleBuffer? {
        guard let formatDescription else { return nil }
        let frames = samples.count / channels
        let length = samples.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: formatDescription,
                                                                   sampleCount: frames, presentationTimeStamp: time,
                                                                   packetDescriptions: nil, sampleBufferOut: &buffer) == noErr else { return nil }
        return buffer
    }
}
