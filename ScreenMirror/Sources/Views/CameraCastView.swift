import AVFoundation
import SwiftUI

struct CameraCastView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var camera = CameraStreamer()
    @State private var showDevices = false

    var body: some View {
        VStack(spacing: 16) {
            CameraPreview(session: camera.session)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if camera.phase == .live {
                        Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.bold())
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.red, in: Capsule())
                            .foregroundStyle(.white)
                            .padding(12)
                    }
                }
                .overlay {
                    if camera.phase == .idle {
                        VStack(spacing: 10) {
                            Image(systemName: "camera.fill").font(.system(size: 44)).foregroundStyle(.tint)
                            Text("Show your camera live on the TV").foregroundStyle(.secondary)
                        }
                    } else if camera.phase == .starting {
                        ProgressView("Starting…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))

            if case .failed(let reason) = camera.phase {
                Text(reason).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }

            Toggle(isOn: $camera.includeMicrophone) {
                Label("Microphone", systemImage: "mic.fill")
            }
            .disabled(camera.phase != .idle)
            .padding(.horizontal, 4)

            HStack(spacing: 12) {
                Button {
                    Task {
                        if camera.phase == .idle {
                            guard cast.isConnected else { showDevices = true; return }
                            await camera.start(cast: cast, quality: settings.quality)
                        } else {
                            camera.stop(cast: cast)
                        }
                    }
                } label: {
                    Label(camera.phase == .idle ? "Start Camera" : "Stop", systemImage: camera.phase == .idle ? "video.fill" : "stop.fill")
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("button.camera")

                Button {
                    camera.switchCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.title2)
                        .frame(width: 56, height: 52)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .accessibilityLabel(Text("Switch camera"))
            }
        }
        .padding()
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Camera")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { camera.stop(cast: cast) }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
