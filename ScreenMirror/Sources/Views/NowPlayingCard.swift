import SwiftUI

/// Compact remote for whatever is playing on the TV.
struct NowPlayingCard: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    var showsSeek = true

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    IconBadge(systemName: icon, color: .accentColor, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Now on TV").font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
                        Text(title).font(.headline).lineLimit(1)
                        if cast.isReconnecting {
                            Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if let end = cast.sleepTimerEnd {
                        Label {
                            Text(end, style: .timer).monospacedDigit()
                        } icon: {
                            Image(systemName: "moon.zzz.fill")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Button {
                        cast.stopCasting()
                    } label: {
                        // A cross, so it isn't mistaken for pause: this ends casting.
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .accessibilityLabel(Text("Stop Casting"))
                    .accessibilityIdentifier("button.stopCasting")
                }

                if showsSeek, cast.playback.duration > 0 {
                    SeekBar()
                }

                if hasTransport {
                    HStack(spacing: 28) {
                        Spacer()
                        Button { cast.seek(to: max(0, cast.playback.currentTime - 10)) } label: {
                            Image(systemName: "gobackward.10")
                        }
                        Button { cast.togglePlayPause() } label: {
                            Image(systemName: cast.playback.state == .playing ? "pause.fill" : "play.fill")
                                .font(.title)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        Button { cast.seek(to: cast.playback.currentTime + 10) } label: {
                            Image(systemName: "goforward.10")
                        }
                        Spacer()
                    }
                    .overlay(alignment: .trailing) {
                        if case .web = cast.activity { qualityMenu }
                    }
                    .font(.title2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                }

                VolumeRow()
            }
        }
    }

    /// Picture quality for web videos. The browser sends the video again when it changes.
    private var qualityMenu: some View {
        Menu {
            Picker("Quality", selection: Binding(get: { settings.webVideoMaxHeight }, set: { settings.webVideoMaxHeight = $0 })) {
                ForEach(AppSettings.webVideoHeights, id: \.self) { height in
                    if height == 0 { Text("Automatic").tag(0) } else { Text(verbatim: "\(height)p").tag(height) }
                }
            }
        } label: {
            Group {
                if settings.webVideoMaxHeight == 0 { Text("Quality") } else { Text(verbatim: "\(settings.webVideoMaxHeight)p") }
            }
                .font(.caption.bold().monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .overlay(Capsule().stroke(.secondary))
        }
        .accessibilityLabel(Text("Quality"))
        .accessibilityIdentifier("button.webQuality")
    }

    private var hasTransport: Bool {
        switch cast.activity {
        case .video, .audio, .web: return true
        default: return false
        }
    }

    private var icon: String {
        switch cast.activity {
        case .photo: return "photo"
        case .video: return "play.rectangle.fill"
        case .audio: return "music.note"
        case .document: return "doc.richtext"
        case .web: return "safari"
        case .frame: return "photo.artframe"
        case .none: return "tv"
        }
    }

    private var title: String {
        switch cast.activity {
        case .photo(let name), .video(let name), .audio(let name), .document(let name), .web(let name): return name
        case .frame: return String(localized: "Photo Frame")
        case .none: return ""
        }
    }
}

struct SeekBar: View {
    @Environment(CastManager.self) private var cast
    @State private var dragValue: Double?

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { dragValue ?? cast.playback.currentTime },
                set: { dragValue = $0 }
            ), in: 0...max(cast.playback.duration, 1)) { editing in
                if !editing, let value = dragValue {
                    cast.seek(to: value)
                    Feedback.selection()
                    dragValue = nil
                }
            }
            HStack {
                Text((dragValue ?? cast.playback.currentTime).timeText)
                Spacer()
                Text("-" + max(0, cast.playback.duration - (dragValue ?? cast.playback.currentTime)).timeText)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct VolumeRow: View {
    @Environment(CastManager.self) private var cast

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: Binding(get: { cast.playback.volume }, set: { cast.setVolume($0) }), in: 0...1)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("TV volume"))
    }
}
