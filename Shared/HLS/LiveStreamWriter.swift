import AVFoundation
import CoreMedia
import CoreVideo
import UniformTypeIdentifiers

/// Encodes the screen (and app audio) into 1-second fMP4 HLS segments.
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

    init(config: MirrorConfig, store: HLSSegmentStore) {
        self.config = config
        self.store = store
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
        writer.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 1)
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
                AVVideoMaxKeyFrameIntervalKey: config.quality.frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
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
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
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
        appendVideo(pixelBuffer: pixelBuffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    /// Appends a frame with a host-clock timestamp (camera, rendered content).
    func appendVideo(pixelBuffer: CVPixelBuffer, time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async { [self] in
            append(pixelBuffer: pixelBuffer, at: time)
            lastPixelBuffer = pixelBuffer
            startRepeatTimerIfNeeded()
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [self] in
            guard sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData,
                  writer?.status == .writing else { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard time >= sessionStartTime else { return }
            audioInput.append(sampleBuffer)
        }
    }

    private func append(pixelBuffer: CVPixelBuffer, at time: CMTime) {
        guard !failed else { return }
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
        timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
        timer.setEventHandler { [weak self] in
            guard let self, let buffer = self.lastPixelBuffer, self.lastVideoTime.isValid else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if CMTimeGetSeconds(CMTimeSubtract(now, self.lastVideoTime)) > 0.19 {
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
            let seconds = duration.map(CMTimeGetSeconds) ?? 1
            store.append(segmentData, duration: seconds.isFinite ? seconds : 1)
        @unknown default:
            break
        }
    }
}
