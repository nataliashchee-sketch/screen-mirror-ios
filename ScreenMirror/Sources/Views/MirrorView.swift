import ReplayKit
import SwiftUI

struct MirrorView: View {
    @Environment(CastManager.self) private var cast
    @Environment(MirrorSession.self) private var mirror
    @Environment(AppSettings.self) private var settings
    @State private var showDevices = false
    @State private var showPrivacyTip = false
    @State private var picker = BroadcastPicker()

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(spacing: 20) {
                hero
                    .padding(.top, 12)

                if !cast.isConnected {
                    Card {
                        HStack(spacing: 12) {
                            Image(systemName: "tv.badge.wifi")
                                .font(.title2)
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("First, choose your TV").font(.headline)
                                Text("Then come back and start mirroring.").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Choose") { showDevices = true }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                        }
                    }
                }

                Button {
                    start()
                } label: {
                    Label(mirror.phase == .idle || isFailed ? "Start Mirroring" : "Stop Mirroring",
                          systemImage: mirror.phase == .idle || isFailed ? "play.fill" : "stop.fill")
                }
                .buttonStyle(.primary)
                .disabled(!cast.isConnected && (mirror.phase == .idle || isFailed))
                .accessibilityIdentifier("button.mirror")
                .background(BroadcastPickerHost(picker: picker).frame(width: 1, height: 1).opacity(0.01))

                TipCard(systemName: "lightbulb", text: "In the window that opens, tap “Start Broadcast”. To stop, tap the red indicator at the top of the screen or come back here.")

                VStack(spacing: 0) {
                    settingRow(icon: "dial.medium", color: .blue, title: "Quality") {
                        Picker("Quality", selection: $settings.quality) {
                            Text("Saver").tag(StreamQuality.saver)
                            Text("Balanced").tag(StreamQuality.balanced)
                            Text("High").tag(StreamQuality.high)
                        }
                        .labelsHidden()
                    }
                    Divider().padding(.leading, 56)
                    settingRow(icon: "speaker.wave.2.fill", color: .pink, title: "Sound from apps") {
                        Toggle("Sound from apps", isOn: $settings.mirrorAudio).labelsHidden()
                    }
                    Divider().padding(.leading, 56)
                    settingRow(icon: "moon.zzz.fill", color: .indigo, title: "Sleep timer") {
                        SleepTimerMenu(minutes: $settings.defaultSleepMinutes)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                if settings.privacyReminder {
                    Card {
                        HStack(alignment: .top, spacing: 12) {
                            IconBadge(systemName: "moon.fill", color: .indigo, size: 32)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Hide notifications from the TV").font(.headline)
                                Text("Turn on Do Not Disturb in Control Center before mirroring, so messages don’t pop up on the big screen.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                Text("The picture on the TV is 2–4 seconds behind the phone. That’s normal for Wi-Fi mirroring and great for photos, videos and presentations.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Screen Mirroring")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private var isFailed: Bool {
        if case .failed = mirror.phase { return true }
        return false
    }

    private var hero: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 150, height: 150)
                Circle()
                    .fill(Color.accentColor.opacity(0.2))
                    .frame(width: 110, height: 110)
                Image(systemName: heroSymbol)
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative.reversing, isActive: mirror.phase == .live)
                    .symbolEffect(.pulse, isActive: mirror.phase == .waitingForBroadcast || mirror.phase == .preparingStream)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(statusTitle)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
            Text(statusSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .animation(.snappy, value: mirror.phase)
    }

    private var heroSymbol: String {
        switch mirror.phase {
        case .live: return "dot.radiowaves.left.and.right"
        case .failed: return "exclamationmark.triangle"
        default: return "rectangle.on.rectangle"
        }
    }

    private var statusTitle: String {
        switch mirror.phase {
        case .idle: return cast.isConnected ? String(localized: "Ready to mirror") : String(localized: "Not connected")
        case .waitingForBroadcast: return String(localized: "Tap “Start Broadcast”")
        case .preparingStream: return String(localized: "Starting the stream…")
        case .live: return String(localized: "Mirroring is on")
        case .failed: return String(localized: "Something went wrong")
        }
    }

    private var statusSubtitle: String {
        switch mirror.phase {
        case .idle: return cast.device.map { String(localized: "TV: \($0.name)") } ?? String(localized: "Choose a TV to begin")
        case .waitingForBroadcast: return String(localized: "Pick Screen Mirror in the list and start.")
        case .preparingStream: return String(localized: "The TV will show your screen in a few seconds.")
        case .live: return String(localized: "Open any app. Everything on your screen is shown on the TV.")
        case .failed(let reason): return reason
        }
    }

    private func start() {
        Feedback.tap()
        if mirror.phase == .idle || isFailed {
            mirror.beginWatching(cast: cast, settings: settings)
            picker.show()
        } else {
            mirror.stop(cast: cast)
        }
    }

    private func settingRow<Accessory: View>(icon: String, color: Color, title: LocalizedStringKey, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemName: icon, color: color, size: 30)
            Text(title)
            Spacer()
            accessory()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Menu for picking the sleep timer length.
struct SleepTimerMenu: View {
    @Binding var minutes: Int
    static let options = [0, 15, 30, 45, 60, 90, 120]

    var body: some View {
        Menu {
            Picker("Sleep timer", selection: $minutes) {
                ForEach(SleepTimerMenu.options, id: \.self) { value in
                    Text(SleepTimerMenu.label(value)).tag(value)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(SleepTimerMenu.label(minutes))
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }
    }

    static func label(_ minutes: Int) -> String {
        if minutes == 0 { return String(localized: "Off") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = Double(minutes) / 60
        return hours == hours.rounded() ? String(localized: "\(Int(hours)) h") : String(localized: "\(minutes) min")
    }
}

/// Keeps a hidden system broadcast picker and opens it on demand.
@Observable
final class BroadcastPicker {
    static let extensionBundleID = (Bundle.main.bundleIdentifier ?? "com.brightcast.screenmirror") + ".broadcast"

    let view: RPSystemBroadcastPickerView = {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = BroadcastPicker.extensionBundleID
        picker.showsMicrophoneButton = false
        return picker
    }()

    func show() {
        for case let button as UIButton in view.subviews {
            button.sendActions(for: .allTouchEvents)
            return
        }
    }
}

struct BroadcastPickerHost: UIViewRepresentable {
    let picker: BroadcastPicker
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView { picker.view }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
