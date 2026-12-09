import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct ScreenMirrorWidgets: WidgetBundle {
    var body: some Widget {
        QuickActionsWidget()
        RemoteWidget()
        CastLiveActivity()
        if #available(iOSApplicationExtension 18.0, *) {
            MirrorControl()
            TVPlayPauseControl()
            TVVolumeUpControl()
            TVVolumeDownControl()
        }
    }
}

// MARK: - Home Screen widget

struct QuickEntry: TimelineEntry {
    let date: Date
}

struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry { QuickEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) { completion(QuickEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        completion(Timeline(entries: [QuickEntry(date: .now)], policy: .never))
    }
}

struct QuickActionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickActions", provider: QuickProvider()) { _ in
            QuickActionsView()
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("Screen Mirror")
        .description("Open the TV remote or cast photos and videos in one tap.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct QuickActionsView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .systemSmall {
            Link(destination: DeepLink.remote.url) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "appletvremote.gen4.fill")
                        .font(.system(size: 34, weight: .semibold))
                    Spacer()
                    Text("TV Remote").font(.headline)
                    Text("Tap to start").font(.caption).opacity(0.8)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Screen Mirror").font(.headline).foregroundStyle(.white)
                HStack(spacing: 10) {
                    action(.music, "music.note", "Music")
                    action(.photos, "photo.fill", "Photos")
                    action(.videos, "play.rectangle.fill", "Videos")
                    action(.remote, "appletvremote.gen4.fill", "Remote")
                }
            }
        }
    }

    private func action(_ link: DeepLink, _ symbol: String, _ title: LocalizedStringKey) -> some View {
        Link(destination: link.url) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 70)
            .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Live Activity

struct CastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CastActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: context.state.symbol)
                    .font(.title)
                    .foregroundStyle(.tint)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.attributes.deviceName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(context.state.startedAt, style: .timer)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 64)
                Button(intent: StopCastingIntent()) {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.symbol).font(.title2).foregroundStyle(.tint)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.attributes.deviceName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: StopCastingIntent()) { Image(systemName: "stop.fill") }
                        .tint(.red)
                }
            } compactLeading: {
                Image(systemName: "tv.fill").foregroundStyle(.tint)
            } compactTrailing: {
                Text(context.state.startedAt, style: .timer).monospacedDigit().frame(width: 44)
            } minimal: {
                Image(systemName: "tv.fill").foregroundStyle(.tint)
            }
        }
    }
}

// MARK: - Control Center

@available(iOSApplicationExtension 18.0, *)
struct MirrorControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.brightcast.screenmirror.control") {
            ControlWidgetButton(action: OpenURLIntent(DeepLink.remote.url)) {
                Label("TV Remote", systemImage: "appletvremote.gen4.fill")
            }
        }
        .displayName("TV Remote")
        .description("Opens the TV remote.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct TVPlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.brightcast.screenmirror.control.playpause") {
            ControlWidgetButton(action: TVRemoteIntent(command: .playPause)) {
                Label("TV Play/Pause", systemImage: "playpause.fill")
            }
        }
        .displayName("TV Play/Pause")
        .description("Pauses or plays on the TV.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct TVVolumeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.brightcast.screenmirror.control.volumeup") {
            ControlWidgetButton(action: TVRemoteIntent(command: .volumeUp)) {
                Label("TV Volume Up", systemImage: "speaker.plus.fill")
            }
        }
        .displayName("TV Volume Up")
        .description("Makes the TV louder.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct TVVolumeDownControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.brightcast.screenmirror.control.volumedown") {
            ControlWidgetButton(action: TVRemoteIntent(command: .volumeDown)) {
                Label("TV Volume Down", systemImage: "speaker.minus.fill")
            }
        }
        .displayName("TV Volume Down")
        .description("Makes the TV quieter.")
    }
}

// MARK: - Remote widget

/// Home Screen widget with TV buttons that work without opening the app.
struct RemoteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TVRemote", provider: QuickProvider()) { _ in
            RemoteWidgetView()
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("TV Remote")
        .description("Volume and pause for your TV, right on the Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct RemoteWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link(destination: DeepLink.remote.url) {
                Label("TV Remote", systemImage: "appletvremote.gen4.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.8))
            }
            if family == .systemSmall {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        key(.volumeDown)
                        key(.volumeUp)
                    }
                    GridRow {
                        key(.playPause)
                        key(.mute)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    key(.power)
                    key(.volumeDown)
                    key(.playPause)
                    key(.volumeUp)
                    key(.mute)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func key(_ command: RemoteCommand) -> some View {
        Button(intent: TVRemoteIntent(command: command)) {
            Image(systemName: command.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(command == .power ? .red : .white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
