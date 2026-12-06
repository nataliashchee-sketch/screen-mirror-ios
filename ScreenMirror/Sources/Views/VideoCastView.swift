import AVFoundation
import PhotosUI
import SwiftUI

struct VideoCastView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var selection: PhotosPickerItem?
    @State private var thumbnail: UIImage?
    @State private var isPreparing = false
    @State private var errorText: String?
    @State private var showDevices = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .aspectRatio(16 / 9, contentMode: .fit)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "play.rectangle.on.rectangle")
                                .font(.system(size: 44))
                                .foregroundStyle(.tint)
                            Text("Pick a video to play it on the TV")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if isPreparing {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Preparing video…").font(.footnote)
                        }
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }

                PhotosPicker(selection: $selection, matching: .videos) {
                    Label(thumbnail == nil ? "Choose Video" : "Choose Another Video", systemImage: "film")
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("button.chooseVideo")

                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }

                if case .video = cast.activity {
                    NowPlayingCard()
                }

                TipCard(systemName: "info.circle", text: "If the TV shows a black screen or no sound, turn on “Maximum compatibility” in Settings → Videos.")
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            Task { await prepareAndCast(item) }
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private func prepareAndCast(_ item: PhotosPickerItem) async {
        errorText = nil
        guard cast.isConnected else { showDevices = true; return }
        isPreparing = true
        defer { isPreparing = false }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { return }
            thumbnail = await Self.thumbnail(for: movie.url)
            let prepared = try await MediaPreparer.prepareVideo(movie.url, compatibility: settings.videoCompatibility)
            guard let url = MediaServer.shared.publish(file: prepared, contentType: "video/mp4") else {
                errorText = String(localized: "Your iPhone is not connected to Wi-Fi.")
                return
            }
            let title = String(localized: "Video")
            var media = CastMedia(url: url, contentType: "video/mp4", title: title)
            if let poster = await MediaPreparer.posterJPEG(for: prepared) {
                media.imageURL = MediaServer.shared.publish(data: poster, name: "poster-\(UUID().uuidString.prefix(6)).jpg", contentType: "image/jpeg")
            }
            if await cast.cast(media, as: .video(title)) {
                AppAnalytics.log("video_cast")
            } else {
                errorText = cast.lastError
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    static func thumbnail(for url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: image)
    }
}
