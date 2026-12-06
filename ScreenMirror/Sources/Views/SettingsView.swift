import StoreKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.requestReview) private var requestReview
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                    } label: {
                        SettingsLabel("Theme", icon: "circle.lefthalf.filled", color: .gray)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsLabel("Accent color", icon: "paintpalette.fill", color: settings.accent.color)
                        AccentPicker(selection: $settings.accent)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Appearance")
                }

                Section("Feedback") {
                    Toggle(isOn: $settings.hapticsEnabled) { SettingsLabel("Vibration", icon: "iphone.radiowaves.left.and.right", color: .pink) }
                    Toggle(isOn: $settings.soundsEnabled) { SettingsLabel("Sounds", icon: "speaker.wave.2.fill", color: .red) }
                    Toggle(isOn: $settings.showTips) { SettingsLabel("Show tips", icon: "lightbulb.fill", color: .yellow) }
                    Toggle(isOn: $settings.reduceMotion) { SettingsLabel("Reduce animations", icon: "figure.walk.motion", color: .teal) }
                }

                Section {
                    Picker(selection: $settings.quality) {
                        Text("Saver").tag(StreamQuality.saver)
                        Text("Balanced").tag(StreamQuality.balanced)
                        Text("High").tag(StreamQuality.high)
                    } label: {
                        SettingsLabel("Quality", icon: "dial.medium.fill", color: .blue)
                    }
                    Toggle(isOn: $settings.mirrorAudio) { SettingsLabel("Sound from apps", icon: "music.note", color: .pink) }
                    Toggle(isOn: $settings.privacyReminder) { SettingsLabel("Do Not Disturb reminder", icon: "moon.fill", color: .indigo) }
                    HStack {
                        SettingsLabel("Sleep timer", icon: "moon.zzz.fill", color: .purple)
                        Spacer()
                        SleepTimerMenu(minutes: $settings.defaultSleepMinutes)
                    }
                } header: {
                    Text("Screen Mirroring")
                } footer: {
                    Text("Saver works best on slow Wi-Fi. High looks sharper on big TVs.")
                }

                Section("Photos") {
                    Picker(selection: $settings.slideshowInterval) {
                        ForEach([3, 5, 8, 10, 15, 30], id: \.self) { Text("\($0) s").tag($0) }
                    } label: {
                        SettingsLabel("Slideshow speed", icon: "timer", color: .orange)
                    }
                    Toggle(isOn: $settings.slideshowShuffle) { SettingsLabel("Shuffle", icon: "shuffle", color: .orange) }
                    Toggle(isOn: $settings.slideshowLoop) { SettingsLabel("Repeat", icon: "repeat", color: .orange) }
                    Picker(selection: $settings.photoMaxSize) {
                        Text("Full HD").tag(1920)
                        Text("4K").tag(3840)
                    } label: {
                        SettingsLabel("Photo quality", icon: "photo.fill", color: .orange)
                    }
                }

                Section {
                    Toggle(isOn: $settings.videoCompatibility) { SettingsLabel("Maximum compatibility", icon: "checkmark.seal.fill", color: .green) }
                } header: {
                    Text("Videos")
                } footer: {
                    Text("Converts videos to a format every TV can play. Takes a little longer to start.")
                }

                Section("Connection") {
                    Toggle(isOn: $settings.autoReconnect) { SettingsLabel("Reconnect automatically", icon: "bolt.horizontal.fill", color: .blue) }
                    Toggle(isOn: $settings.keepScreenAwake) { SettingsLabel("Keep iPhone awake", icon: "sun.max.fill", color: .yellow) }
                }

                Section {
                    Toggle(isOn: $settings.analyticsEnabled) { SettingsLabel("Share anonymous statistics", icon: "chart.bar.fill", color: .gray) }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        SettingsLabel("Language and permissions", icon: "globe", color: .blue)
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Statistics help us improve the app. They never include your photos, videos or screen.")
                }

                Section {
                    ShareLink(item: DiagnosticsLog.shared.report()) {
                        SettingsLabel("Send a problem report", icon: "ladybug.fill", color: .red)
                    }
                } header: {
                    Text("Help")
                } footer: {
                    Text("If something doesn’t work, send this report to the developer. It contains no photos, videos or personal data.")
                }

                Section("About") {
                    Button { requestReview() } label: { SettingsLabel("Rate the app", icon: "star.fill", color: .yellow) }
                    ShareLink(item: URL(string: "https://apps.apple.com/app/id6843508962")!) {
                        SettingsLabel("Share with friends", icon: "square.and.arrow.up.fill", color: .green)
                    }
                    NavigationLink { GuideDetailView(topic: .connect) } label: { SettingsLabel("How to use", icon: "book.fill", color: .indigo) }
                    Button {
                        settings.hasOnboarded = false
                    } label: {
                        SettingsLabel("Show welcome screens", icon: "hand.wave.fill", color: .orange)
                    }
                    HStack {
                        SettingsLabel("Version", icon: "info.circle.fill", color: .gray)
                        Spacer()
                        Text(Bundle.main.appVersion).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Reset All Settings", role: .destructive) { confirmReset = true }
                } footer: {
                    Text("Free forever. No subscriptions, no purchases, no ads.")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("Settings")
            .tint(settings.accent.color)
            .confirmationDialog("Reset all settings?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) {
                    settings.resetAll()
                    Feedback.success()
                }
            }
            .onChange(of: settings.hapticsEnabled) { _, _ in Feedback.selection() }
            .onChange(of: settings.accent) { _, _ in Feedback.selection() }
        }
    }
}

struct SettingsLabel: View {
    let title: LocalizedStringKey
    let icon: String
    let color: Color

    init(_ title: LocalizedStringKey, icon: String, color: Color) {
        self.title = title
        self.icon = icon
        self.color = color
    }

    var body: some View {
        Label {
            Text(title).foregroundStyle(.primary)
        } icon: {
            IconBadge(systemName: icon, color: color, size: 29)
        }
    }
}

struct AccentPicker: View {
    @Binding var selection: AppSettings.Accent

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(AppSettings.Accent.allCases) { accent in
                    Button {
                        withAnimation(.snappy) { selection = accent }
                    } label: {
                        Circle()
                            .fill(accent.color.gradient)
                            .frame(width: 32, height: 32)
                            .overlay {
                                if selection == accent {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                            .overlay(Circle().strokeBorder(.primary.opacity(selection == accent ? 0.25 : 0), lineWidth: 3).padding(-4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(accent.rawValue.capitalized))
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
        }
    }
}

extension Bundle {
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
