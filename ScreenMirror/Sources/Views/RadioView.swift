import SwiftUI

/// Internet radio stations to play on the TV.
struct RadioView: View {
    @Environment(CastManager.self) private var cast
    @State private var stations: [RadioStation] = []
    @State private var favorites: [RadioStation] = RadioService.favorites()
    @State private var query = ""
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var playing: RadioStation?
    @State private var showDevices = false

    var body: some View {
        List {
            if !favorites.isEmpty && query.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { row($0) }
                        .onDelete { favorites.remove(atOffsets: $0); RadioService.setFavorites(favorites) }
                }
            }
            Section {
                if isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if let errorText {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorText).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await load() } }
                    }
                } else if stations.isEmpty {
                    Text("No stations found.").foregroundStyle(.secondary)
                }
                ForEach(stations) { row($0) }
            } header: {
                Text(query.isEmpty ? LocalizedStringKey("Popular") : LocalizedStringKey("Results"))
            } footer: {
                Text("Stations from radio-browser.info, a free open directory.")
            }
        }
        .navigationTitle("Internet Radio")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("Station name"))
        .onSubmit(of: .search) { Task { await load() } }
        .onChange(of: query) { _, value in if value.isEmpty { Task { await load() } } }
        .task { if stations.isEmpty { await load() } }
        .refreshable { await load() }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private func row(_ station: RadioStation) -> some View {
        Button {
            Task { await play(station) }
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: station.iconURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "radio.fill").foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.orange.gradient)
                }
                .frame(width: 44, height: 44)
                .background(Color(.secondarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name).foregroundStyle(.primary).lineLimit(1)
                    Text(station.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if playing == station {
                    Image(systemName: "waveform").foregroundStyle(.tint)
                        .symbolEffect(.variableColor.iterative, isActive: cast.playback.state == .playing)
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                toggleFavorite(station)
            } label: {
                Label(isFavorite(station) ? LocalizedStringKey("Remove") : LocalizedStringKey("Favorite"), systemImage: isFavorite(station) ? "star.slash" : "star")
            }
            .tint(.yellow)
        }
        .contextMenu {
            Button {
                toggleFavorite(station)
            } label: {
                Label(isFavorite(station) ? LocalizedStringKey("Remove from Favorites") : LocalizedStringKey("Add to Favorites"), systemImage: "star")
            }
        }
    }

    private func isFavorite(_ station: RadioStation) -> Bool { favorites.contains { $0.id == station.id } }

    private func toggleFavorite(_ station: RadioStation) {
        if isFavorite(station) { favorites.removeAll { $0.id == station.id } } else { favorites.insert(station, at: 0) }
        RadioService.setFavorites(favorites)
        Feedback.selection()
    }

    private func load() async {
        isLoading = true
        errorText = nil
        defer { isLoading = false }
        do {
            let text = query.trimmingCharacters(in: .whitespaces)
            stations = text.isEmpty
                ? try await RadioService.popular(countryCode: Locale.current.region?.identifier)
                : try await RadioService.search(text)
        } catch {
            errorText = String(localized: "Could not load stations. Check the internet connection.")
        }
    }

    private func play(_ station: RadioStation) async {
        guard cast.isConnected else { showDevices = true; return }
        guard let url = station.streamURL else { return }
        var media = CastMedia(url: url, contentType: station.contentType, title: station.name, isLive: true)
        media.artist = String(localized: "Internet Radio")
        media.imageURL = station.iconURL
        if await cast.cast(media, as: .audio(station.name)) {
            playing = station
            AppAnalytics.log("radio_cast")
        }
    }
}
