import MediaPlayer
import PhotosUI
import SwiftUI

/// Makes a slideshow video from photos and a song, then plays it on the TV.
struct SlideshowMakerView: View {
    @Environment(CastManager.self) private var cast
    @State private var selection: [PhotosPickerItem] = []
    @State private var thumbnails: [UIImage] = []
    @State private var musicURL: URL?
    @State private var musicTitle: String?
    @State private var transition: SlideTransition = .zoom
    @State private var seconds = 5
    @State private var showFiles = false
    @State private var showLibrary = false
    @State private var showDevices = false
    @State private var progress: Double?
    @State private var errorText: String?
    @State private var renderTask: Task<Void, Never>?
    @State private var lastVideo: URL?

    static let maxPhotos = 60

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $selection, maxSelectionCount: Self.maxPhotos, matching: .images) {
                    SourceRow(title: selection.isEmpty ? LocalizedStringKey("Choose Photos") : LocalizedStringKey("Change Photos"),
                              subtitle: "Up to 60 photos", symbol: "photo.on.rectangle.angled", color: .orange)
                }
                .accessibilityIdentifier("button.slideshowPhotos")
                if !thumbnails.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, image in
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
            } header: {
                Text("Photos (\(selection.count))")
            }

            Section {
                Button { showFiles = true } label: {
                    SourceRow(title: "Files", subtitle: "MP3, M4A, WAV and more", symbol: "folder.fill", color: .blue)
                }
                Button { openLibrary() } label: {
                    SourceRow(title: "iPhone Music Library", subtitle: "Songs you bought or synced", symbol: "music.note.list", color: .pink)
                }
                if let musicTitle {
                    HStack {
                        Label(musicTitle, systemImage: "music.note").lineLimit(1)
                        Spacer()
                        Button { musicURL = nil; self.musicTitle = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("Music")
            } footer: {
                Text(musicTitle == nil ? LocalizedStringKey("Without a song the slideshow plays silently.") : LocalizedStringKey("The song repeats if it is shorter than the slideshow."))
            }

            Section("Style") {
                Picker("Transition", selection: $transition) {
                    Text("Zoom").tag(SlideTransition.zoom)
                    Text("Fade").tag(SlideTransition.fade)
                    Text("Slide").tag(SlideTransition.slide)
                }
                .pickerStyle(.segmented)
                Picker("Each photo", selection: $seconds) {
                    ForEach([3, 5, 8, 12], id: \.self) { Text("\($0) s").tag($0) }
                }
            }

            Section {
                if let progress {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Creating the slideshow…").font(.headline)
                        ProgressView(value: progress)
                        Button("Cancel", role: .cancel) { renderTask?.cancel() }
                    }
                } else {
                    Button {
                        start()
                    } label: {
                        Label("Create and Play on TV", systemImage: "play.tv.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primary)
                    .disabled(selection.isEmpty)
                    .accessibilityIdentifier("button.slideshow")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if let errorText { Text(errorText).foregroundStyle(.red).font(.footnote) }
            } footer: {
                Text("The iPhone turns your photos and song into a video with smooth transitions, then the TV plays it.")
            }
        }
        .navigationTitle("Slideshow with Music")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, items in Task { await loadThumbnails(items) } }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            Task {
                if let track = await MusicCastView.importTrack(url) {
                    musicURL = track.file
                    musicTitle = track.title
                }
            }
        }
        .sheet(isPresented: $showLibrary) {
            MediaLibraryPicker { items in
                Task {
                    guard let item = items.first else { return }
                    if let track = await MusicCastView.importLibraryItem(item) {
                        musicURL = track.file
                        musicTitle = track.title
                    } else {
                        errorText = String(localized: "This song is protected by Apple Music and can’t be used.")
                    }
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
        .onDisappear { renderTask?.cancel() }
    }

    private func openLibrary() {
        MPMediaLibrary.requestAuthorization { status in
            Task { @MainActor in
                if status == .authorized { showLibrary = true }
                else { errorText = String(localized: "Allow access to Media & Apple Music in iPhone Settings → Screen Mirror.") }
            }
        }
    }

    private func loadThumbnails(_ items: [PhotosPickerItem]) async {
        var images: [UIImage] = []
        for item in items.prefix(12) {
            if let data = try? await item.loadTransferable(type: Data.self),
               let thumb = MediaPreparer.thumbnail(from: data, size: 160) {
                images.append(thumb)
            }
        }
        thumbnails = images
    }

    private func start() {
        guard cast.isConnected else { showDevices = true; return }
        errorText = nil
        progress = 0
        let items = selection
        let music = musicURL
        let options = SlideshowRenderer.Options(secondsPerPhoto: Double(seconds), transition: transition)
        renderTask = Task {
            defer { progress = nil }
            do {
                var files: [URL] = []
                for (index, item) in items.enumerated() {
                    try Task.checkCancellation()
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let jpeg = MediaPreparer.jpeg(from: data, maxSize: 2200) {
                        let file = MediaPreparer.tempDirectory.appendingPathComponent("slide-photo-\(index)-\(UUID().uuidString.prefix(6)).jpg")
                        try jpeg.write(to: file)
                        files.append(file)
                    }
                    progress = 0.1 * Double(index + 1) / Double(items.count)
                }
                let video = try await Task.detached(priority: .userInitiated) {
                    try await SlideshowRenderer.render(photos: files, music: music, options: options) { value in
                        Task { @MainActor in progress = 0.1 + 0.9 * value }
                    }
                }.value
                files.forEach { try? FileManager.default.removeItem(at: $0) }
                if let lastVideo { try? FileManager.default.removeItem(at: lastVideo) }
                lastVideo = video
                await play(video)
                AppAnalytics.log("slideshow_video", ["photos": files.count, "music": music != nil ? 1 : 0, "style": options.transition.rawValue])
            } catch is CancellationError {
            } catch {
                DiagnosticsLog.shared.add("slideshow failed: \(error.localizedDescription)")
                errorText = String(localized: "The slideshow could not be created. Try fewer photos.")
            }
        }
    }

    private func play(_ video: URL) async {
        guard let url = MediaServer.shared.publish(file: video, contentType: "video/mp4") else { return }
        let title = String(localized: "Slideshow")
        await cast.cast(CastMedia(url: url, contentType: "video/mp4", title: title), as: .video(title))
    }
}
