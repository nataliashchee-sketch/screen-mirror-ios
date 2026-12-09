import AVFoundation
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

/// Plays music files on the TV with cover art and an animated visual.
struct MusicCastView: View {
    @Environment(CastManager.self) private var cast
    @State private var tracks: [Track] = []
    @State private var current: Track?
    @State private var showImporter = false
    @State private var showDevices = false
    @State private var showLibrary = false
    @State private var showLink = false
    @State private var linkText = ""
    @State private var notice: String?
    @State private var isImporting = false
    @State private var launcher = TVAppLauncher()

    struct Track: Identifiable, Equatable {
        let id = UUID()
        let file: URL
        let title: String
        let artist: String?
        let artwork: UIImage?
    }

    var body: some View {
        List {
            Section {
                MusicVisualizer(isPlaying: cast.playback.state == .playing && isMusic, artwork: current?.artwork)
                    .frame(height: 220)
                    .listRowInsets(EdgeInsets())
                VStack(alignment: .leading, spacing: 4) {
                    Text(current?.title ?? playingName ?? String(localized: "Nothing playing")).font(.title3.bold()).lineLimit(1)
                    Text(current?.artist ?? String(localized: "Add songs, radio or a link below")).foregroundStyle(.secondary).lineLimit(1)
                }
                if isMusic { NowPlayingCard(showsSeek: true).listRowInsets(EdgeInsets()) }
            }

            Section {
                ForEach(tracks) { track in
                    Button {
                        Task { await play(track) }
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let art = track.artwork { Image(uiImage: art).resizable().scaledToFill() }
                                else { Image(systemName: "music.note").foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.pink.gradient) }
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading) {
                                Text(track.title).foregroundStyle(.primary).lineLimit(1)
                                if let artist = track.artist { Text(artist).font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if current == track {
                                Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: cast.playback.state == .playing).foregroundStyle(.tint)
                            }
                        }
                    }
                }
                .onDelete { tracks.remove(atOffsets: $0) }
                if isImporting { HStack { ProgressView(); Text("Adding songs…").foregroundStyle(.secondary) } }
                if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("Songs")
            }

            Section {
                Button { showImporter = true } label: {
                    SourceRow(title: "Files", subtitle: "MP3, M4A, WAV and more", symbol: "folder.fill", color: .blue)
                }
                .accessibilityIdentifier("button.addSongs")
                Button { openLibrary() } label: {
                    SourceRow(title: "iPhone Music Library", subtitle: "Songs you bought or synced", symbol: "music.note.list", color: .pink)
                }
                .accessibilityIdentifier("button.musicLibrary")
                NavigationLink { RadioView() } label: {
                    SourceRow(title: "Internet Radio", subtitle: "Thousands of free stations", symbol: "radio.fill", color: .orange)
                }
                .accessibilityIdentifier("button.radio")
                Button { linkText = UIPasteboard.general.hasURLs ? (UIPasteboard.general.url?.absoluteString ?? "") : ""; showLink = true } label: {
                    SourceRow(title: "Link", subtitle: "A song or stream address", symbol: "link", color: .teal)
                }
                .accessibilityIdentifier("button.musicLink")
            } header: {
                Text("Add Music")
            }

            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                    ForEach(TVApp.music) { app in
                        TVAppTile(app: app) { Task { await launcher.open(app, cast: cast) } }
                            .overlay { if launcher.isBusy(app) { ProgressView() } }
                    }
                }
                .padding(.vertical, 6)
                if let message = launcher.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("Music Services on the TV")
            } footer: {
                Text("Opens the app on your Android TV or Google TV with the remote, then choose music there. In Spotify on your iPhone you can also tap the devices button to play on the TV. Apple Music songs are protected by Apple and can’t be sent to the TV by other apps.")
            }
        }
        .navigationTitle("Music")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { if let track = await Self.importTrack(url) { tracks.append(track) } } }
        }
        .sheet(isPresented: $showLibrary) {
            MediaLibraryPicker { items in Task { await importLibrary(items) } }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $launcher.showPairing) {
            NavigationStack { RemoteView() }
        }
        .alert("Play a link", isPresented: $showLink) {
            TextField("https://…", text: $linkText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Play on TV") { Task { await playLink() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Paste the address of a song (MP3, M4A) or an internet radio stream.")
        }
        .onChange(of: cast.playback.state) { old, new in
            // Play the next song when one ends.
            if old == .playing, new == .idle, isMusic, let current, let index = tracks.firstIndex(of: current), index + 1 < tracks.count {
                Task { await play(tracks[index + 1]) }
            }
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private var playingName: String? {
        if case .audio(let name) = cast.activity { return name }
        return nil
    }

    private func openLibrary() {
        MPMediaLibrary.requestAuthorization { status in
            Task { @MainActor in
                if status == .authorized {
                    showLibrary = true
                } else {
                    notice = String(localized: "Allow access to Media & Apple Music in iPhone Settings → Screen Mirror.")
                }
            }
        }
    }

    private func importLibrary(_ items: [MPMediaItem]) async {
        isImporting = true
        defer { isImporting = false }
        var skipped = 0
        for item in items {
            if let track = await Self.importLibraryItem(item) { tracks.append(track) } else { skipped += 1 }
        }
        notice = skipped > 0
            ? String(localized: "\(skipped) songs are protected by Apple Music and can’t be sent to the TV.")
            : nil
        AppAnalytics.log("music_library_added", ["count": items.count - skipped])
    }

    private func playLink() async {
        guard cast.isConnected else { showDevices = true; return }
        guard let url = BrowserModel.url(from: linkText), url.scheme?.hasPrefix("http") == true else {
            notice = String(localized: "This doesn’t look like a link.")
            return
        }
        let ext = url.pathExtension.lowercased()
        let isStream = ext == "m3u8" || ext.isEmpty
        let type = ext == "m3u8" ? "application/x-mpegURL" : (ext.isEmpty ? "audio/mpeg" : MediaServer.mimeType(forExtension: ext))
        let title = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? (url.host() ?? "")
        let media = CastMedia(url: url, contentType: type.hasPrefix("audio") || type.contains("mpegURL") ? type : "audio/mpeg",
                              title: title.isEmpty ? (url.host() ?? "Link") : title, isLive: isStream)
        if await cast.cast(media, as: .audio(media.title)) {
            current = nil
            notice = nil
            AppAnalytics.log("music_link_cast")
        }
    }

    /// Copies a song from the iPhone music library. Songs protected by Apple
    /// Music (DRM) or only in iCloud can't be read and return nil.
    static func importLibraryItem(_ item: MPMediaItem) async -> Track? {
        guard let assetURL = item.assetURL, !item.hasProtectedAsset else { return nil }
        let asset = AVURLAsset(url: assetURL)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        let output = MediaPreparer.tempDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        export.outputURL = output
        export.outputFileType = .m4a
        await export.export()
        guard export.status == .completed else { return nil }
        let artwork = item.artwork?.image(at: CGSize(width: 600, height: 600))
        return Track(file: output, title: item.title ?? output.lastPathComponent, artist: item.artist, artwork: artwork)
    }

    private var isMusic: Bool {
        if case .audio = cast.activity { return true }
        return false
    }

    private func play(_ track: Track) async {
        guard cast.isConnected else { showDevices = true; return }
        guard let url = MediaServer.shared.publish(file: track.file) else { return }
        var imageURL: URL?
        let cover = Self.cover(for: track)
        if let data = cover.jpegData(compressionQuality: 0.85) {
            imageURL = MediaServer.shared.publish(data: data, name: "cover-\(track.id.uuidString.prefix(8)).jpg", contentType: "image/jpeg")
        }
        let type = MediaServer.mimeType(forExtension: track.file.pathExtension)
        var media = CastMedia(url: url, contentType: type.hasPrefix("audio") ? type : "audio/mpeg", title: track.title)
        media.artist = track.artist
        media.imageURL = imageURL
        if await cast.cast(media, as: .audio(track.title)) {
            current = track
            AppAnalytics.log("music_cast")
        }
    }

    static func importTrack(_ url: URL) async -> Track? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let local = MediaPreparer.tempDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        guard (try? FileManager.default.copyItem(at: url, to: local)) != nil else { return nil }
        let asset = AVURLAsset(url: local)
        var title = url.deletingPathExtension().lastPathComponent
        var artist: String?
        var artwork: UIImage?
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                switch item.commonKey {
                case .commonKeyTitle: if let value = try? await item.load(.stringValue) { title = value }
                case .commonKeyArtist: artist = try? await item.load(.stringValue)
                case .commonKeyArtwork: if let data = try? await item.load(.dataValue) { artwork = UIImage(data: data) }
                default: break
                }
            }
        }
        return Track(file: local, title: title, artist: artist, artwork: artwork)
    }

    /// A 1280×720 cover for the TV screen.
    @MainActor
    static func cover(for track: Track) -> UIImage {
        let view = ZStack {
            LinearGradient(colors: [.pink, .purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 60) {
                Group {
                    if let art = track.artwork { Image(uiImage: art).resizable().scaledToFill() }
                    else { Image(systemName: "music.note").font(.system(size: 180)).foregroundStyle(.white.opacity(0.9)) }
                }
                .frame(width: 440, height: 440)
                .background(.white.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
                .shadow(radius: 30)
                VStack(alignment: .leading, spacing: 16) {
                    Text(track.title).font(.system(size: 64, weight: .bold, design: .rounded)).lineLimit(2)
                    if let artist = track.artist { Text(artist).font(.system(size: 40, design: .rounded)).opacity(0.85) }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: 620, alignment: .leading)
            }
        }
        .frame(width: 1280, height: 720)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.uiImage ?? UIImage()
    }
}

/// Animated bars that move while music plays.
struct MusicVisualizer: View {
    let isPlaying: Bool
    let artwork: UIImage?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            ZStack {
                if let artwork {
                    Image(uiImage: artwork).resizable().scaledToFill().blur(radius: 30).opacity(0.6)
                } else {
                    LinearGradient(colors: [.pink, .purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(0..<24, id: \.self) { bar in
                        let phase = Double(bar) * 0.55
                        let level = isPlaying ? (sin(time * 3.1 + phase) * 0.5 + 0.5) * (sin(time * 1.7 + phase * 1.9) * 0.35 + 0.65) : 0.08
                        Capsule()
                            .fill(.white.opacity(0.9))
                            .frame(width: 7, height: max(6, 150 * level))
                    }
                }
                .animation(.linear(duration: 1 / 30), value: time)
            }
            .clipped()
        }
    }
}

/// A row in the "Add Music" list.
struct SourceRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemName: symbol, color: color, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// The system picker for songs in the iPhone music library.
struct MediaLibraryPicker: UIViewControllerRepresentable {
    let onPick: ([MPMediaItem]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.allowsPickingMultipleItems = true
        picker.showsCloudItems = false
        picker.showsItemsWithProtectedAssets = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: MPMediaPickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        let parent: MediaLibraryPicker
        init(_ parent: MediaLibraryPicker) { self.parent = parent }

        func mediaPicker(_ mediaPicker: MPMediaPickerController, didPickMediaItems collection: MPMediaItemCollection) {
            parent.onPick(collection.items)
            parent.dismiss()
        }

        func mediaPickerDidCancel(_ mediaPicker: MPMediaPickerController) {
            parent.dismiss()
        }
    }
}
