import AVFoundation
import Observation
import UIKit

/// Streams the iPhone camera (and microphone) live to the TV.
@MainActor
@Observable
final class CameraStreamer: NSObject {
    enum Phase: Equatable { case idle, starting, live, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var usingFrontCamera = false
    var includeMicrophone = true

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let outputQueue = DispatchQueue(label: "camera.output", qos: .userInteractive)
    private var server: LiveStreamServer?
    private var writer: LiveStreamWriter?
    private var videoOutput = AVCaptureVideoDataOutput()
    private var audioOutput = AVCaptureAudioDataOutput()
    private var castTask: Task<Void, Never>?

    func start(cast: CastManager, quality: StreamQuality) async {
        guard phase == .idle || isFailed else { return }
        phase = .starting
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            phase = .failed(String(localized: "Allow camera access in Settings to show the camera on TV."))
            return
        }
        if includeMicrophone { _ = await AVCaptureDevice.requestAccess(for: .audio) }

        let server = LiveStreamServer(port: MirrorConstants.cameraPort)
        do { try server.start() } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        let writer = LiveStreamWriter(config: MirrorConfig(quality: quality, includeAudio: includeMicrophone), store: server.store, repeatsFrames: false)
        self.server = server
        self.writer = writer
        WriterBox.shared.writer = writer
        configureSession(front: usingFrontCamera)

        castTask = Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                if server.store.isReady { break }
            }
            guard let self, !Task.isCancelled else { return }
            guard let ip = NetworkInfo.wifiIPv4Address(),
                  let url = URL(string: "http://\(ip):\(MirrorConstants.cameraPort)\(MirrorConstants.playlistPath)") else {
                self.phase = .failed(String(localized: "Your iPhone is not connected to Wi-Fi."))
                return
            }
            let media = CastMedia(url: url, contentType: "application/x-mpegURL", title: String(localized: "Camera"), isLive: true, fragmentedMP4: true)
            if await cast.cast(media, as: .camera) {
                self.phase = .live
                AppAnalytics.log("camera_started")
            } else {
                self.phase = .failed(cast.lastError ?? String(localized: "The TV could not open the stream."))
            }
        }
    }

    func stop(cast: CastManager) {
        castTask?.cancel()
        sessionQueue.async { [session] in session.stopRunning() }
        writer?.finish()
        writer = nil
        WriterBox.shared.writer = nil
        server?.stop()
        server = nil
        if cast.activity == .camera { cast.stopCasting() }
        phase = .idle
    }

    func switchCamera() {
        usingFrontCamera.toggle()
        configureSession(front: usingFrontCamera)
        Feedback.tap()
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func configureSession(front: Bool) {
        let includeMic = includeMicrophone
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let session = self.session
            session.beginConfiguration()
            session.sessionPreset = .hd1280x720
            session.inputs.forEach { session.removeInput($0) }
            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
               let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            if includeMic, let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
                session.addInput(input)
            }
            if !session.outputs.contains(self.videoOutput), session.canAddOutput(self.videoOutput) {
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                self.videoOutput.setSampleBufferDelegate(self, queue: self.outputQueue)
                session.addOutput(self.videoOutput)
            }
            if includeMic, !session.outputs.contains(self.audioOutput), session.canAddOutput(self.audioOutput) {
                self.audioOutput.setSampleBufferDelegate(self, queue: self.outputQueue)
                session.addOutput(self.audioOutput)
            }
            if let connection = self.videoOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoMirroringSupported { connection.isVideoMirrored = front }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }
}

extension CameraStreamer: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let writer = WriterBox.shared.writer else { return }
        if output is AVCaptureVideoDataOutput {
            writer.appendVideo(sampleBuffer)
        } else {
            writer.appendAudio(sampleBuffer)
        }
    }
}

/// Lets the capture callback reach the writer without hopping to the main actor.
final class WriterBox {
    static let shared = WriterBox()
    private let lock = NSLock()
    private var _writer: LiveStreamWriter?
    var writer: LiveStreamWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
    }
}
