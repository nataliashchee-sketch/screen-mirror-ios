import AVFoundation
import CoreImage
import UIKit

enum SlideTransition: String, CaseIterable, Identifiable {
    case fade, slide, zoom
    var id: String { rawValue }
}

/// Turns photos (and a song) into an MP4 video with smooth transitions, so the
/// TV can play the whole slideshow with music as one video.
enum SlideshowRenderer {
    struct Options {
        var secondsPerPhoto: Double = 5
        var transition: SlideTransition = .fade
        var size = CGSize(width: 1920, height: 1080)
        var fps: Int32 = 30
        static let transitionSeconds = 1.0
    }

    enum RenderError: Error { case noPhotos, writerFailed, exportFailed }

    /// - Parameters:
    ///   - photos: JPEG files on disk, in order.
    ///   - music: an audio file, or nil for a silent slideshow.
    static func render(photos: [URL], music: URL?, options: Options,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard !photos.isEmpty else { throw RenderError.noPhotos }
        let video = MediaPreparer.tempDirectory.appendingPathComponent("slideshow-\(UUID().uuidString.prefix(8)).mp4")
        try await writeVideo(photos: photos, options: options, to: video) { progress($0 * (music == nil ? 1 : 0.85)) }
        guard let music else { return video }
        let result = try await addMusic(music, to: video)
        progress(1)
        return result
    }

    // MARK: Video

    private static func writeVideo(photos: [URL], options: Options, to output: URL,
                                   progress: (Double) -> Void) async throws {
        let width = Int(options.size.width), height = Int(options.size.height)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 8_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw RenderError.writerFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RenderError.writerFailed }
        writer.startSession(atSourceTime: .zero)

        let context = CIContext(options: [.cacheIntermediates: false])
        let canvas = CGRect(origin: .zero, size: options.size)
        let perPhoto = max(options.secondsPerPhoto, 2)
        let totalFrames = Int((Double(photos.count) * perPhoto * Double(options.fps)).rounded())
        var cards: [Int: CIImage] = [:]

        func card(_ index: Int) -> CIImage {
            if let cached = cards[index] { return cached }
            let made = makeCard(photos[index], canvas: canvas)
            cards = cards.filter { $0.key >= index - 1 }
            cards[index] = made
            return made
        }

        for frame in 0..<totalFrames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            let time = Double(frame) / Double(options.fps)
            let image = composeFrame(time: time, count: photos.count, perPhoto: perPhoto,
                                     transition: options.transition, canvas: canvas, card: card)
            guard let pool = adaptor.pixelBufferPool else { throw RenderError.writerFailed }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw RenderError.writerFailed }
            context.render(image, to: buffer, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            if !adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: options.fps)) {
                throw writer.error ?? RenderError.writerFailed
            }
            if frame % 15 == 0 { progress(Double(frame) / Double(totalFrames)) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RenderError.writerFailed }
        progress(1)
    }

    /// The picture for one moment of the slideshow.
    static func composeFrame(time: Double, count: Int, perPhoto: Double, transition: SlideTransition,
                             canvas: CGRect, card: (Int) -> CIImage) -> CIImage {
        let index = min(Int(time / perPhoto), count - 1)
        let local = time - Double(index) * perPhoto
        let progress = local / perPhoto
        var image = place(card(index), progress: progress, index: index, transition: transition, canvas: canvas)
        let fadeStart = perPhoto - Options.transitionSeconds
        if local > fadeStart, index + 1 < count {
            let p = CGFloat((local - fadeStart) / Options.transitionSeconds)
            let eased = p * p * (3 - 2 * p)
            let next = place(card(index + 1), progress: 0, index: index + 1, transition: transition, canvas: canvas)
            switch transition {
            case .slide:
                let shift = canvas.width * eased
                image = next.transformed(by: CGAffineTransform(translationX: canvas.width - shift, y: 0))
                    .composited(over: image.transformed(by: CGAffineTransform(translationX: -shift, y: 0)))
            case .fade, .zoom:
                image = fade(next, alpha: eased).composited(over: image)
            }
        }
        return image.composited(over: CIImage(color: .black).cropped(to: canvas)).cropped(to: canvas)
    }

    /// Slow zoom ("Ken Burns") for the zoom style, still picture otherwise.
    private static func place(_ card: CIImage, progress: Double, index: Int, transition: SlideTransition, canvas: CGRect) -> CIImage {
        guard transition == .zoom else { return card }
        let scale = 1 + 0.12 * CGFloat(progress)
        let direction: CGFloat = index % 2 == 0 ? 1 : -1
        let drift = canvas.width * 0.03 * CGFloat(progress) * direction
        let transform = CGAffineTransform(translationX: canvas.midX + drift, y: canvas.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -canvas.midX, y: -canvas.midY)
        return card.transformed(by: transform)
    }

    private static func fade(_ image: CIImage, alpha: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
    }

    /// The whole photo on a soft blurred copy of itself, filling the TV.
    static func makeCard(_ url: URL, canvas: CGRect) -> CIImage {
        guard let photo = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            return CIImage(color: .black).cropped(to: canvas)
        }
        let extent = photo.extent
        let origin = photo.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let fit = min(canvas.width / extent.width, canvas.height / extent.height)
        let fill = max(canvas.width / extent.width, canvas.height / extent.height)
        let front = origin.transformed(by: CGAffineTransform(scaleX: fit, y: fit))
        let frontPlaced = front.transformed(by: CGAffineTransform(
            translationX: (canvas.width - extent.width * fit) / 2, y: (canvas.height - extent.height * fit) / 2))
        let back = origin.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
            .transformed(by: CGAffineTransform(translationX: (canvas.width - extent.width * fill) / 2,
                                               y: (canvas.height - extent.height * fill) / 2))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 40)
            .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.25, kCIInputSaturationKey: 0.9])
            .cropped(to: canvas)
        return frontPlaced.composited(over: back).cropped(to: canvas)
    }

    // MARK: Music

    /// Adds the song (repeated if it is shorter) to the slideshow video.
    private static func addMusic(_ music: URL, to video: URL) async throws -> URL {
        let audioFile = try await aac(music)
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audioFile)
        let composition = AVMutableComposition()
        guard let videoSource = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioSource = try await audioAsset.loadTracks(withMediaType: .audio).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return video }
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoSource, at: .zero)
        var cursor = CMTime.zero
        while CMTimeCompare(cursor, videoDuration) < 0, CMTimeCompare(audioDuration, .zero) > 0 {
            let piece = CMTimeMinimum(audioDuration, CMTimeSubtract(videoDuration, cursor))
            try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: audioSource, at: cursor)
            cursor = CMTimeAdd(cursor, piece)
        }
        let output = MediaPreparer.tempDirectory.appendingPathComponent("slideshow-music-\(UUID().uuidString.prefix(8)).mp4")
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw RenderError.exportFailed
        }
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw export.error ?? RenderError.exportFailed }
        try? FileManager.default.removeItem(at: video)
        return output
    }

    /// Converts any song to AAC, which every TV plays.
    private static func aac(_ url: URL) async throws -> URL {
        if url.pathExtension.lowercased() == "m4a" { return url }
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw RenderError.exportFailed
        }
        let output = MediaPreparer.tempDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        export.outputURL = output
        export.outputFileType = .m4a
        await export.export()
        guard export.status == .completed else { throw export.error ?? RenderError.exportFailed }
        return output
    }
}
