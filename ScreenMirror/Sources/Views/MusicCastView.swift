import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Plays music files on the TV with cover art and an animated visual.
struct MusicCastView: View {
    @Environment(CastManager.self) private var cast
    @State private var tracks: [Track] = []
    @State private var current: Track?
    @State private var showImporter = false
    @State private var showDevices = false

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
                    Text(current?.title ?? String(localized: "Nothing playing")).font(.title3.bold()).lineLimit(1)
                    Text(current?.artist ?? String(localized: "Pick songs from Files")).foregroundStyle(.secondary).lineLimit(1)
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
                Button { showImporter = true } label: { Label("Add Songs", systemImage: "plus.circle.fill") }
                    .accessibilityIdentifier("button.addSongs")
            } header: {
                Text("Songs")
            } footer: {
                Text("Add MP3, M4A, WAV or other music files from the Files app. Songs from Apple Music are protected and can’t be sent.")
            }
        }
        .navigationTitle("Music")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { if let track = await Self.importTrack(url) { tracks.append(track) } } }
        }
        .onChange(of: cast.playback.state) { old, new in
            // Play the next song when one ends.
            if old == .playing, new == .idle, isMusic, let current, let index = tracks.firstIndex(of: current), index + 1 < tracks.count {
                Task { await play(tracks[index + 1]) }
            }
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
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
