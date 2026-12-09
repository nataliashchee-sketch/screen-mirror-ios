import SwiftUI

struct HomeView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @State private var showDevices = false
    @State private var path: [DeepLink] = []

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ConnectionCard(showDevices: $showDevices)

                    if cast.activity != .none {
                        NowPlayingCard()
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    NavigationLink {
                        RemoteView()
                    } label: {
                        RemoteHeroTile()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tile.remote")

                    Text("Cast to TV")
                        .font(.title3.bold())
                        .padding(.top, 4)

                    LazyVGrid(columns: columns, spacing: 12) {
                        NavigationLink { PhotosCastView() } label: {
                            FeatureTile(title: "Photos", subtitle: "Pictures and slideshows", systemName: "photo.on.rectangle.angled", color: .orange)
                        }
                        .accessibilityIdentifier("tile.photos")
                        NavigationLink { VideoCastView() } label: {
                            FeatureTile(title: "Videos", subtitle: "From your gallery", systemName: "play.rectangle.fill", color: .pink)
                        }
                        .accessibilityIdentifier("tile.videos")
                        NavigationLink { MusicCastView() } label: {
                            FeatureTile(title: "Music", subtitle: "Songs, Spotify, YouTube Music", systemName: "music.note", color: .red)
                        }
                        .accessibilityIdentifier("tile.music")
                        NavigationLink { RadioView() } label: {
                            FeatureTile(title: "Internet Radio", subtitle: "Thousands of free stations", systemName: "radio.fill", color: .yellow)
                        }
                        .accessibilityIdentifier("tile.radio")
                        NavigationLink { DocumentsCastView() } label: {
                            FeatureTile(title: "Documents", subtitle: "PDF, slides, magnifier", systemName: "doc.richtext.fill", color: .blue)
                        }
                        .accessibilityIdentifier("tile.documents")
                        NavigationLink { BrowserCastView() } label: {
                            FeatureTile(title: "Browser", subtitle: "Videos from websites", systemName: "safari.fill", color: .teal)
                        }
                        .accessibilityIdentifier("tile.browser")
                    }
                    .buttonStyle(.plain)

                    Text("For special moments")
                        .font(.title3.bold())
                        .padding(.top, 4)

                    VStack(spacing: 12) {
                        NavigationLink { SlideshowMakerView() } label: {
                            WideFeatureTile(title: "Slideshow with Music", subtitle: "Photos, a song and smooth transitions", systemName: "sparkles.rectangle.stack.fill", color: .indigo)
                        }
                        .accessibilityIdentifier("tile.slideshow")
                        NavigationLink { PartyModeView() } label: {
                            WideFeatureTile(title: "Party Mode", subtitle: "Guests send photos by QR", systemName: "party.popper.fill", color: .purple)
                        }
                        .accessibilityIdentifier("tile.party")
                        NavigationLink { PhotoFrameView() } label: {
                            WideFeatureTile(title: "Photo Frame", subtitle: "Clock and weather on TV", systemName: "photo.artframe", color: .green)
                        }
                        .accessibilityIdentifier("tile.frame")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .animation(.snappy, value: cast.activity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Screen Mirror")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Feedback.tap()
                        showDevices = true
                    } label: {
                        Image(systemName: cast.isConnected ? "tv.fill" : "tv")
                            .symbolEffect(.bounce, value: cast.isConnected)
                    }
                    .accessibilityLabel(Text("Choose TV"))
                    .accessibilityIdentifier("toolbar.devices")
                }
            }
            .sheet(isPresented: $showDevices) {
                DevicePickerView()
            }
            .navigationDestination(for: DeepLink.self) { link in
                HomeView.destination(for: link)
            }
            .onChange(of: router.pending) { _, link in openPending(link) }
            .onAppear { openPending(router.pending) }
        }
    }

    private func openPending(_ link: DeepLink?) {
        guard let link else { return }
        router.pending = nil
        path = [link]
    }

    @ViewBuilder
    static func destination(for link: DeepLink) -> some View {
        switch link {
        case .photos: PhotosCastView()
        case .videos: VideoCastView()
        case .documents: DocumentsCastView()
        case .music: MusicCastView()
        case .browser: BrowserCastView()
        case .party: PartyModeView()
        case .frame: PhotoFrameView()
        case .remote: RemoteView()
        }
    }
}

/// Shows which TV is connected, or invites the user to pick one.
struct ConnectionCard: View {
    @Environment(CastManager.self) private var cast
    @Binding var showDevices: Bool

    var body: some View {
        Button {
            Feedback.tap()
            showDevices = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.15))
                        .frame(width: 52, height: 52)
                    Image(systemName: cast.device?.symbolName ?? "tv")
                        .font(.title2)
                        .foregroundStyle(statusColor)
                        .symbolEffect(.pulse, isActive: isConnecting)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("card.connection")
    }

    private var isConnecting: Bool {
        if case .connecting = cast.connection { return true }
        return false
    }

    private var statusColor: Color {
        switch cast.connection {
        case .connected: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .accentColor
        }
    }

    private var title: String {
        switch cast.connection {
        case .connected: return cast.device?.name ?? String(localized: "Connected")
        case .connecting(let name): return String(localized: "Connecting to \(name)…")
        case .failed: return String(localized: "Connection failed")
        case .disconnected: return String(localized: "Connect to a TV")
        }
    }

    private var subtitle: String {
        switch cast.connection {
        case .connected: return String(localized: "Connected · Tap to change")
        case .connecting: return String(localized: "Just a moment")
        case .failed(let reason): return reason.isEmpty ? String(localized: "Tap to try again") : reason
        case .disconnected:
            let count = cast.discovery.devices.count
            return count == 0 ? String(localized: "Searching your Wi-Fi…") : String(localized: "TVs found nearby: \(count)")
        }
    }
}

/// The big Remote tile at the top of the home screen.
struct RemoteHeroTile: View {
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("TV Remote")
                    .font(.title2.bold())
                Text("Control your TV and open YouTube, Netflix and more in one tap")
                    .font(.subheadline)
                    .opacity(0.9)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "appletvremote.gen4.fill")
                .font(.system(size: 44, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .leading)
        .background(
            LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }
}
