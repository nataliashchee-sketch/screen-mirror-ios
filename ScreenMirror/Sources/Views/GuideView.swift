import SwiftUI

/// Step-by-step how-to guide.
struct GuideView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    GuideHeader()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section("Start here") {
                    NavigationLink { GuideDetailView(topic: .connect) } label: { GuideRow(topic: .connect) }
                    NavigationLink { GuideDetailView(topic: .mirror) } label: { GuideRow(topic: .mirror) }
                }
                Section("Cast your media") {
                    NavigationLink { GuideDetailView(topic: .photos) } label: { GuideRow(topic: .photos) }
                    NavigationLink { GuideDetailView(topic: .videos) } label: { GuideRow(topic: .videos) }
                }
                Section("Help") {
                    NavigationLink { TroubleshootView() } label: { GuideRow(topic: .troubleshoot) }
                    NavigationLink { FAQView() } label: { GuideRow(topic: .faq) }
                }
            }
            .navigationTitle("Guide")
        }
    }
}

enum GuideTopic: String, CaseIterable, Identifiable {
    case connect, mirror, photos, videos, troubleshoot, faq
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .connect: return "Connect to your TV"
        case .mirror: return "Mirror your screen"
        case .photos: return "Photos and slideshows"
        case .videos: return "Play videos"
        case .troubleshoot: return "TV not found?"
        case .faq: return "Questions and answers"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .connect: return "Takes 10 seconds"
        case .mirror: return "Your whole screen, with sound"
        case .photos: return "Show memories on the big screen"
        case .videos: return "With pause and rewind"
        case .troubleshoot: return "Quick fixes that always help"
        case .faq: return "Delay, sound, privacy and more"
        }
    }

    var symbol: String {
        switch self {
        case .connect: return "tv.badge.wifi"
        case .mirror: return "rectangle.on.rectangle"
        case .photos: return "photo.on.rectangle.angled"
        case .videos: return "play.rectangle.fill"
        case .troubleshoot: return "wrench.and.screwdriver.fill"
        case .faq: return "questionmark.bubble.fill"
        }
    }

    var color: Color {
        switch self {
        case .connect: return .blue
        case .mirror: return .indigo
        case .photos: return .orange
        case .videos: return .pink
        case .troubleshoot: return .gray
        case .faq: return .green
        }
    }

    var steps: [GuideStep] {
        switch self {
        case .connect:
            return [
                GuideStep(symbol: "wifi", title: "Join the same Wi-Fi", text: "Connect your iPhone to the same Wi-Fi network as your TV."),
                GuideStep(symbol: "power", title: "Turn on the TV", text: "Smart TVs and Chromecast are found only when they are switched on."),
                GuideStep(symbol: "tv", title: "Tap the TV button", text: "On the Cast tab, tap “Connect to a TV” and choose your TV from the list."),
                GuideStep(symbol: "checkmark.circle.fill", title: "Done!", text: "A green check means you are connected. Next time the app connects by itself.")
            ]
        case .mirror:
            return [
                GuideStep(symbol: "tv", title: "Connect to a TV", text: "Choose your TV first."),
                GuideStep(symbol: "rectangle.on.rectangle", title: "Open Screen Mirroring", text: "Tap the big Screen Mirroring card, then “Start Mirroring”."),
                GuideStep(symbol: "record.circle", title: "Start Broadcast", text: "iOS opens a window. Make sure Screen Mirror is selected and tap “Start Broadcast”."),
                GuideStep(symbol: "apps.iphone", title: "Use any app", text: "In a few seconds the TV shows your screen. Open any app, it is mirrored with sound."),
                GuideStep(symbol: "stop.circle", title: "Stop", text: "Tap the red indicator at the top of the screen, or “Stop Mirroring” in the app.")
            ]
        case .photos:
            return [
                GuideStep(symbol: "photo.on.rectangle.angled", title: "Open Photos", text: "On the Cast tab, tap Photos and choose pictures from your library."),
                GuideStep(symbol: "hand.tap", title: "Tap to show", text: "Tap any photo to show it on the TV."),
                GuideStep(symbol: "play.fill", title: "Slideshow", text: "Tap Slideshow. Change speed, shuffle and repeat in Settings.")
            ]
        case .videos:
            return [
                GuideStep(symbol: "film", title: "Choose a video", text: "On the Cast tab, tap Videos and pick a video from your library."),
                GuideStep(symbol: "playpause.fill", title: "Control it", text: "Pause, rewind 10 seconds or drag the slider to jump anywhere."),
                GuideStep(symbol: "speaker.wave.2.fill", title: "Volume", text: "Use the volume slider in the app to change the TV volume.")
            ]
        case .troubleshoot, .faq:
            return []
        }
    }
}

struct GuideStep: Identifiable {
    let id = UUID()
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey
}

struct GuideHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "sparkles.tv.fill")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
            Text("How to use Screen Mirror")
                .font(.title2.bold())
            Text("Short, simple steps. You’ll be watching on the big screen in under a minute.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}

struct GuideRow: View {
    let topic: GuideTopic

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(systemName: topic.symbol, color: topic.color, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(topic.title)
                Text(topic.subtitle).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct GuideDetailView: View {
    let topic: GuideTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    IconBadge(systemName: topic.symbol, color: topic.color, size: 56)
                    Text(topic.title).font(.title2.bold())
                }
                .padding(.bottom, 8)

                ForEach(Array(topic.steps.enumerated()), id: \.element.id) { index, step in
                    HStack(alignment: .top, spacing: 14) {
                        ZStack {
                            Circle().fill(topic.color.gradient).frame(width: 34, height: 34)
                            Text("\(index + 1)").font(.headline).foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Label(step.title, systemImage: step.symbol)
                                .font(.headline)
                                .labelStyle(.titleAndIcon)
                            Text(step.text)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TroubleshootView: View {
    @Environment(CastManager.self) private var cast

    private let fixes: [(String, LocalizedStringKey, LocalizedStringKey)] = [
        ("wifi", "Same Wi-Fi", "Check that the iPhone and TV use the same Wi-Fi network. Guest networks and some routers block devices from seeing each other."),
        ("lock.shield", "Allow Local Network", "Open iPhone Settings → Screen Mirror and turn on Local Network."),
        ("power", "Restart the TV", "Turn the TV off and on again. Unplugging it for 10 seconds helps even more."),
        ("tv", "Chromecast built-in", "Android TV, Google TV, Xiaomi, Sony, Philips, TCL and Chromecast work right away. On some TVs open the Chromecast built-in app once."),
        ("tv.inset.filled", "Samsung and LG", "Turn on the TV’s media sharing (DLNA / “Share content” / “Device connection manager”) in the TV settings."),
        ("vpn.and.wifi", "Turn off VPN", "A VPN on the iPhone can hide the TV. Turn it off while casting."),
        ("arrow.clockwise", "Search again", "Pull down the TV list to search again.")
    ]

    var body: some View {
        List {
            Section {
                ForEach(Array(fixes.enumerated()), id: \.offset) { _, fix in
                    HStack(alignment: .top, spacing: 14) {
                        IconBadge(systemName: fix.0, color: .accentColor, size: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fix.1).font(.headline)
                            Text(fix.2).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                if !cast.discovery.otherTVNames.isEmpty {
                    Text("Also seen on your network: \(cast.discovery.otherTVNames.joined(separator: ", "))")
                }
            }
            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label("Open iPhone Settings", systemImage: "gear")
                }
                Button {
                    cast.discovery.refresh()
                    Feedback.tap()
                } label: {
                    Label("Search again", systemImage: "arrow.clockwise")
                }
            }
        }
        .navigationTitle("TV not found?")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FAQView: View {
    private let items: [(LocalizedStringKey, LocalizedStringKey)] = [
        ("Is the app really free?", "Yes. No subscriptions, no purchases and no ads."),
        ("Why is the TV a few seconds behind?", "Mirroring over Wi-Fi uses a live video stream. A 2–4 second delay is normal and doesn’t matter for photos, videos and presentations."),
        ("There is no sound on the TV", "Turn on “Sound from apps” in Screen Mirroring. Some apps (for example, streaming services) block screen recording, so they show black or play without sound."),
        ("Will people see my notifications?", "iOS shows notifications in the mirrored picture. Turn on Do Not Disturb or a Focus before mirroring to hide them."),
        ("Does it use mobile data?", "No. Everything goes directly over your home Wi-Fi."),
        ("Which TVs are supported?", "Android TV, Google TV and every TV with Chromecast built-in (Xiaomi, Sony, Philips, TCL, Hisense and more), Chromecast dongles, and many Samsung and LG TVs through DLNA.")
    ]

    var body: some View {
        List {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                DisclosureGroup {
                    Text(item.1)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } label: {
                    Text(item.0).font(.headline)
                }
            }
        }
        .navigationTitle("Questions and answers")
        .navigationBarTitleDisplayMode(.inline)
    }
}
