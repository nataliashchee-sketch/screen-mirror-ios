import Network
import SwiftUI

/// Android TV / Google TV remote control.
struct RemoteView: View {
    @Environment(CastManager.self) private var cast
    private var remote: AndroidTVRemote { .shared }
    @State private var code = ""
    @State private var mode: PadMode = .buttons
    @State private var showNumbers = false
    @State private var openedMessage: String?

    enum PadMode: String, CaseIterable { case buttons, touchpad }
    @FocusState private var codeFocused: Bool

    private var tvs: [(String, NWEndpoint)] {
        cast.discovery.remoteCapable.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        Group {
            switch remote.phase {
            case .connected:
                controls
            case .needsCode, .pairing:
                pairingView
            default:
                chooser
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Remote")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if remote.phase == .connected {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Disconnect") { remote.disconnect() }
                }
            }
        }
        .onAppear {
            // Reconnect by itself to a TV paired before.
            if remote.phase == .idle {
                Task { await remote.connectToKnownTV(cast.discovery.remoteCapable, preferring: cast.device?.name) }
            }
        }
        .onChange(of: tvs.count) { _, _ in
            if remote.phase == .idle {
                Task { await remote.connectToKnownTV(cast.discovery.remoteCapable, preferring: cast.device?.name) }
            }
        }
        .sheet(isPresented: $showNumbers) {
            NumberPad { remote.press($0) }
                .presentationDetents([.height(360)])
        }
    }

    private var chooser: some View {
        List {
            Section {
                ForEach(tvs, id: \.0) { name, endpoint in
                    Button {
                        Task { await remote.connect(name: name, endpoint: endpoint) }
                    } label: {
                        HStack {
                            IconBadge(systemName: "appletvremote.gen4.fill", color: .green, size: 34)
                            VStack(alignment: .leading) {
                                Text(name).foregroundStyle(.primary)
                                Text(AndroidTVRemote.isPaired(name) ? "Paired" : "Tap to pair").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if remote.phase == .connecting && remote.tvName == name { ProgressView() }
                        }
                    }
                }
                if tvs.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Looking for Android TV and Google TV…").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Android TV and Google TV")
            } footer: {
                Text("Works with Xiaomi, Sony, TCL, Philips, Hisense and Chromecast with Google TV. The TV must be on the same Wi-Fi.")
            }
            if case .failed(let reason) = remote.phase {
                Section {
                    Text(reason).foregroundStyle(.red)
                    if !remote.tvName.isEmpty {
                        Button("Pair again") { Task { await remote.pairAgain() } }
                            .accessibilityIdentifier("button.pairAgain")
                    }
                }
            }
        }
    }

    private var pairingView: some View {
        VStack(spacing: 20) {
            Image(systemName: "number.square.fill")
                .font(.system(size: 60))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
            Text("Enter the code from the TV").font(.title2.bold())
            Text("A 6-character code is now shown on \(remote.tvName).")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TextField("Code", text: $code)
                .font(.system(size: 36, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .focused($codeFocused)
                .onChange(of: code) { _, value in code = String(value.uppercased().filter(\.isHexDigit).prefix(6)) }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            Button {
                remote.submit(code: code)
            } label: {
                if remote.phase == .pairing { ProgressView().tint(.white) } else { Text("Pair") }
            }
            .buttonStyle(.primary)
            .disabled(code.count != 6)
            Spacer()
        }
        .padding(24)
        .onAppear { codeFocused = true }
    }

    private func open(_ app: TVApp) {
        remote.openApp(app)
        AppAnalytics.log("tv_app_opened", ["app": app.id])
        withAnimation { openedMessage = String(localized: "Opening \(app.name) on the TV…") }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation { openedMessage = nil }
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(spacing: 22) {
                RemoteBody {
                    VStack(spacing: 22) {
                        HStack {
                            RemoteKey(symbol: "power", tint: .red, label: "Power") { remote.press(.power) }
                            Spacer()
                            Text(remote.tvName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                            Spacer()
                            RemoteKey(symbol: "rectangle.portrait.and.arrow.right", label: "Input") { remote.press(.input) }
                        }

                        Picker("Mode", selection: $mode) {
                            Text("Buttons").tag(PadMode.buttons)
                            Text("Touchpad").tag(PadMode.touchpad)
                        }
                        .pickerStyle(.segmented)
                        .colorScheme(.dark)

                        Group {
                            if mode == .buttons {
                                DPad { remote.press($0) }
                            } else {
                                Touchpad { remote.press($0) }
                            }
                        }
                        .frame(height: 250)

                        HStack {
                            RemoteKey(symbol: "arrow.uturn.backward", label: "Back") { remote.press(.back) }
                            Spacer()
                            RemoteKey(symbol: "house.fill", label: "Home") { remote.press(.home) }
                            Spacer()
                            RemoteKey(symbol: "mic.fill", label: "Voice") { remote.press(.assistant) }
                            Spacer()
                            RemoteKey(symbol: "gearshape.fill", label: "Settings") { remote.press(.settings) }
                        }

                        HStack(alignment: .center) {
                            Rocker(up: "plus", down: "minus", title: "VOL",
                                   onUp: { remote.press(.volumeUp) }, onDown: { remote.press(.volumeDown) })
                            Spacer()
                            VStack(spacing: 14) {
                                HStack(spacing: 14) {
                                    RemoteKey(symbol: "backward.fill", small: true, label: "Rewind") { remote.press(.rewind) }
                                    RemoteKey(symbol: "playpause.fill", small: true, label: "Play/Pause") { remote.press(.playPause) }
                                    RemoteKey(symbol: "forward.fill", small: true, label: "Fast forward") { remote.press(.fastForward) }
                                }
                                HStack(spacing: 14) {
                                    RemoteKey(symbol: "speaker.slash.fill", small: true, label: "Mute") { remote.press(.mute) }
                                    RemoteKey(symbol: "number", small: true, label: "Numbers") { showNumbers = true }
                                    RemoteKey(symbol: "line.3.horizontal", small: true, label: "Menu") { remote.press(.menu) }
                                }
                            }
                            Spacer()
                            Rocker(up: "chevron.up", down: "chevron.down", title: "CH",
                                   onUp: { remote.press(.channelUp) }, onDown: { remote.press(.channelDown) })
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Apps").font(.title3.bold())
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 14) {
                        ForEach(TVApp.all) { app in
                            TVAppTile(app: app, compact: true) { open(app) }
                        }
                    }
                    Text("An app opens only if it is installed on the TV.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 16)
        }
        .overlay(alignment: .bottom) {
            if let message = openedMessage {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
        }
    }
}

/// The dark body of the remote.
struct RemoteBody<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(20)
            .background(
                LinearGradient(colors: [Color(white: 0.2), Color(white: 0.08)], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 36, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            .padding(.horizontal)
    }
}

/// A round key on the remote body.
struct RemoteKey: View {
    let symbol: String
    var tint: Color = .white
    var small = false
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: small ? 17 : 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: small ? 50 : 58, height: small ? 50 : 58)
                .background(
                    LinearGradient(colors: [Color(white: 0.3), Color(white: 0.18)], startPoint: .top, endPoint: .bottom),
                    in: Circle()
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.1)))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text(label))
    }
}

/// Volume or channel rocker.
struct Rocker: View {
    let up: String
    let down: String
    let title: String
    let onUp: () -> Void
    let onDown: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onUp) {
                Image(systemName: up).frame(width: 58, height: 54).contentShape(Rectangle())
            }
            Text(title).font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.5))
            Button(action: onDown) {
                Image(systemName: down).frame(width: 58, height: 54).contentShape(Rectangle())
            }
        }
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(.white)
        .buttonStyle(PressableStyle())
        .background(
            LinearGradient(colors: [Color(white: 0.3), Color(white: 0.18)], startPoint: .top, endPoint: .bottom),
            in: Capsule()
        )
        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
    }
}

/// Shrinks a little while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Swipe to move, tap to select, like the touch surface of a real remote.
struct Touchpad: View {
    let press: (AndroidTVRemote.Key) -> Void
    @State private var touch: CGPoint?

    var body: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.1)))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "hand.draw").font(.title)
                    Text("Swipe to move, tap to select").font(.footnote)
                }
                .foregroundStyle(.white.opacity(0.4))
            }
            .overlay {
                if let touch {
                    Circle().fill(.white.opacity(0.25)).frame(width: 60, height: 60).position(touch)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { touch = $0.location }
                .onEnded { value in
                    touch = nil
                    let dx = value.translation.width, dy = value.translation.height
                    if max(abs(dx), abs(dy)) < 12 {
                        press(.center)
                    } else if abs(dx) > abs(dy) {
                        press(dx > 0 ? .right : .left)
                    } else {
                        press(dy > 0 ? .down : .up)
                    }
                })
            .accessibilityIdentifier("remote.touchpad")
    }
}

/// Number keys for TV channels.
struct NumberPad: View {
    let press: (AndroidTVRemote.Key) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Channel numbers").font(.headline).padding(.top, 20)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 14) {
                ForEach([1, 2, 3, 4, 5, 6, 7, 8, 9], id: \.self) { number in key(number) }
                Color.clear.frame(height: 1)
                key(0)
            }
            .padding(.horizontal, 30)
            Spacer()
        }
    }

    private func key(_ number: Int) -> some View {
        Button {
            press(.digit(number))
            Feedback.tap()
        } label: {
            Text("\(number)").font(.title.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 56)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .foregroundStyle(.primary)
    }
}

struct RemoteButton: View {
    enum Shape { case circle, capsuleTop, capsuleBottom }
    let symbol: String
    var tint: Color = .primary
    var shape: Shape = .circle
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 64, height: 64)
                .background(Color(.secondarySystemGroupedBackground), in: background)
        }
        .buttonStyle(.plain)
    }

    private var background: UnevenRoundedRectangle {
        switch shape {
        case .circle: return UnevenRoundedRectangle(cornerRadii: .init(topLeading: 32, bottomLeading: 32, bottomTrailing: 32, topTrailing: 32))
        case .capsuleTop: return UnevenRoundedRectangle(cornerRadii: .init(topLeading: 32, bottomLeading: 4, bottomTrailing: 4, topTrailing: 32))
        case .capsuleBottom: return UnevenRoundedRectangle(cornerRadii: .init(topLeading: 4, bottomLeading: 32, bottomTrailing: 32, topTrailing: 4))
        }
    }
}

/// Round direction pad with OK in the middle. Swipes on it move the selection too.
struct DPad: View {
    let press: (AndroidTVRemote.Key) -> Void

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.3), Color(white: 0.16)], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(.white.opacity(0.1)))
                .frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
            VStack {
                arrow("chevron.up", .up)
                Spacer()
                arrow("chevron.down", .down)
            }
            .frame(height: 225)
            HStack {
                arrow("chevron.left", .left)
                Spacer()
                arrow("chevron.right", .right)
            }
            .frame(width: 225)
            Button { press(.center) } label: {
                Text("OK").font(.title3.bold())
                    .foregroundStyle(.white)
                    .frame(width: 100, height: 100)
                    .background(Color.accentColor.gradient, in: Circle())
                    .shadow(color: Color.accentColor.opacity(0.5), radius: 10)
            }
            .buttonStyle(PressableStyle())
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            let dx = value.translation.width, dy = value.translation.height
            if abs(dx) > abs(dy) { press(dx > 0 ? .right : .left) } else { press(dy > 0 ? .down : .up) }
        })
    }

    private func arrow(_ symbol: String, _ key: AndroidTVRemote.Key) -> some View {
        Button { press(key) } label: {
            Image(systemName: symbol).font(.title2.bold()).foregroundStyle(.white)
                .frame(width: 64, height: 64).contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}
