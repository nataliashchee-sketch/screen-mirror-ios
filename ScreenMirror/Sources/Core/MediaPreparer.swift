import AVFoundation
import CoreTransferable
import UIKit
import UniformTypeIdentifiers

/// A video file picked from Photos, copied to a temporary folder.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let target = MediaPreparer.tempDirectory.appendingPathComponent(UUID().uuidString + "." + (received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension))
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedMovie(url: target)
        }
    }
}

enum MediaPreparer {
    static let tempDirectory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cast", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Removes files left from earlier casts.
    static func cleanUp() {
        try? FileManager.default.removeItem(at: tempDirectory)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    /// Converts image data to a JPEG no larger than `maxSize` pixels on its longest side.
    static func jpeg(from data: Data, maxSize: Int) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        return jpeg(from: image, maxSize: maxSize)
    }

    static func jpeg(from image: UIImage, maxSize: Int) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        let scale = longest > CGFloat(maxSize) ? CGFloat(maxSize) / longest : 1
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.85)
    }

    static func thumbnail(from data: Data, size: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumbOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Repackages a video as MP4 (fast, no quality loss). In compatibility mode
    /// it is re-encoded to H.264 1080p, which every TV can play.
    static func prepareVideo(_ url: URL, compatibility: Bool) async throws -> URL {
        let asset = AVURLAsset(url: url)
        // iPhone videos are often HEVC and HDR (Dolby Vision). Many TVs show a
        // black screen for those, so they are always converted to H.264.
        let needsConversion = await needsConversion(asset)
        DiagnosticsLog.shared.add("video: convert=\(compatibility || needsConversion)")
        let preset = (compatibility || needsConversion) ? AVAssetExportPreset1920x1080 : AVAssetExportPresetPassthrough
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { return url }
        let output = tempDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        if let error = export.error { throw error }
        try? FileManager.default.removeItem(at: url)
        return output
    }

    /// True when the video is not plain H.264 SDR.
    static func needsConversion(_ asset: AVAsset) async -> Bool {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return false }
        if let characteristics = try? await track.load(.mediaCharacteristics),
           characteristics.contains(.containsHDRVideo) { return true }
        guard let formats = try? await track.load(.formatDescriptions), let format = formats.first else { return false }
        return CMFormatDescriptionGetMediaSubType(format) != kCMVideoCodecType_H264
    }

    /// A JPEG preview the TV shows while the video loads.
    static func posterJPEG(for url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        guard let image = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.8)
    }

    static func videoTitle(for url: URL) -> String {
        String(localized: "Video")
    }
}
