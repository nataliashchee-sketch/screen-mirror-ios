import Network
import SwiftUI

/// Android TV / Google TV remote control.
struct RemoteView: View {
    @Environment(CastManager.self) private var cast
    @State private var remote = AndroidTVRemote()
    @State private var code = ""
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
        .onDisappear { remote.disconnect() }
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

    private var controls: some View {
        VStack(spacing: 24) {
            Text(remote.tvName).font(.headline).foregroundStyle(.secondary)
            HStack(spacing: 28) {
                RemoteButton(symbol: "power", tint: .red) { remote.press(.power) }
                RemoteButton(symbol: "house.fill") { remote.press(.home) }
                RemoteButton(symbol: "mic.fill") { remote.press(.assistant) }
                RemoteButton(symbol: "gearshape.fill") { remote.press(.settings) }
            }

            DPad { remote.press($0) }

            HStack(spacing: 28) {
                RemoteButton(symbol: "arrow.uturn.backward") { remote.press(.back) }
                RemoteButton(symbol: "playpause.fill") { remote.press(.playPause) }
                RemoteButton(symbol: "line.3.horizontal") { remote.press(.menu) }
            }

            HStack(spacing: 20) {
                VStack(spacing: 0) {
                    RemoteButton(symbol: "plus", shape: .capsuleTop) { remote.press(.volumeUp) }
                    RemoteButton(symbol: "minus", shape: .capsuleBottom) { remote.press(.volumeDown) }
                }
                RemoteButton(symbol: "speaker.slash.fill") { remote.press(.mute) }
                VStack(spacing: 0) {
                    RemoteButton(symbol: "chevron.up", shape: .capsuleTop) { remote.press(.channelUp) }
                    RemoteButton(symbol: "chevron.down", shape: .capsuleBottom) { remote.press(.channelDown) }
                }
            }
            Spacer()
        }
        .padding(.top, 20)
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
            Circle().fill(Color(.secondarySystemGroupedBackground)).frame(width: 240, height: 240)
            VStack {
                arrow("chevron.up", .up)
                Spacer()
                arrow("chevron.down", .down)
            }
            .frame(height: 220)
            HStack {
                arrow("chevron.left", .left)
                Spacer()
                arrow("chevron.right", .right)
            }
            .frame(width: 220)
            Button { press(.center) } label: {
                Text("OK").font(.title3.bold())
                    .frame(width: 96, height: 96)
                    .background(Color.accentColor.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            let dx = value.translation.width, dy = value.translation.height
            if abs(dx) > abs(dy) { press(dx > 0 ? .right : .left) } else { press(dy > 0 ? .down : .up) }
        })
    }

    private func arrow(_ symbol: String, _ key: AndroidTVRemote.Key) -> some View {
        Button { press(key) } label: {
            Image(systemName: symbol).font(.title2.bold()).frame(width: 60, height: 60).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
