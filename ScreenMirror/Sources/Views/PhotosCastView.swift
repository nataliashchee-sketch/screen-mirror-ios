import PhotosUI
import SwiftUI

struct PhotosCastView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var selection: [PhotosPickerItem] = []
    @State private var photos: [PickedPhoto] = []
    @State private var current: Int?
    @State private var slideshowTask: Task<Void, Never>?
    @State private var isLoading = false
    @State private var showDevices = false

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]

    var body: some View {
        Group {
            if photos.isEmpty {
                ContentUnavailableView {
                    Label("Show photos on TV", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Pick photos from your library. Tap one to show it, or start a slideshow.")
                } actions: {
                    PhotosPicker(selection: $selection, maxSelectionCount: 200, matching: .images) {
                        Text("Choose Photos")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("button.choosePhotos")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            Button {
                                Task { await show(index) }
                            } label: {
                                Color(.secondarySystemFill)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if let thumb = photo.thumbnail {
                                            Image(uiImage: thumb).resizable().scaledToFill()
                                        }
                                    }
                                    .clipped()
                                    .overlay(alignment: .topTrailing) {
                                        if current == index {
                                            Image(systemName: "tv.fill")
                                                .font(.caption)
                                                .padding(6)
                                                .background(.tint, in: Circle())
                                                .foregroundStyle(.white)
                                                .padding(6)
                                        }
                                    }
                                    .overlay {
                                        if current == index {
                                            RoundedRectangle(cornerRadius: 0).strokeBorder(.tint, lineWidth: 3)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 140)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !photos.isEmpty { controls }
        }
        .overlay {
            if isLoading { ProgressView().controlSize(.large) }
        }
        .navigationTitle("Photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !photos.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $selection, maxSelectionCount: 200, matching: .images) {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .onChange(of: selection) { _, items in
            Task { await load(items) }
        }
        .onDisappear { slideshowTask?.cancel() }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let error = cast.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            HStack(spacing: 20) {
                Button { Task { await step(-1) } } label: {
                    Image(systemName: "chevron.left.circle.fill").font(.largeTitle)
                }
                .disabled(current == nil)
                Button {
                    toggleSlideshow()
                } label: {
                    Label(slideshowTask == nil ? "Slideshow" : "Pause", systemImage: slideshowTask == nil ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                Button { Task { await step(1) } } label: {
                    Image(systemName: "chevron.right.circle.fill").font(.largeTitle)
                }
                .disabled(current == nil)
            }
            .symbolRenderingMode(.hierarchical)
            HStack {
                Label("\(settings.slideshowInterval) s", systemImage: "timer")
                Spacer()
                if settings.slideshowShuffle { Label("Shuffle", systemImage: "shuffle") }
                if settings.slideshowLoop { Label("Repeat", systemImage: "repeat") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding()
        .background(.regularMaterial)
    }

    private func load(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        isLoading = true
        var loaded: [PickedPhoto] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                loaded.append(PickedPhoto(item: item, thumbnail: MediaPreparer.thumbnail(from: data, size: 300)))
            }
        }
        photos = loaded
        isLoading = false
        if cast.isConnected, !photos.isEmpty { await show(0) }
    }

    private func show(_ index: Int) async {
        guard photos.indices.contains(index) else { return }
        guard cast.isConnected else { showDevices = true; return }
        Feedback.selection()
        current = index
        guard let data = try? await photos[index].item.loadTransferable(type: Data.self),
              let jpeg = MediaPreparer.jpeg(from: data, maxSize: settings.photoMaxSize) else { return }
        let file = MediaPreparer.tempDirectory.appendingPathComponent("photo-\(index)-\(UUID().uuidString.prefix(6)).jpg")
        try? jpeg.write(to: file)
        guard let url = MediaServer.shared.publish(file: file, contentType: "image/jpeg") else {
            cast.clearError()
            return
        }
        let title = String(localized: "Photo \(index + 1) of \(photos.count)")
        await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: title), as: .photo(title))
    }

    private func step(_ delta: Int) async {
        guard !photos.isEmpty else { return }
        let next = ((current ?? -1) + delta + photos.count) % photos.count
        await show(next)
    }

    private func toggleSlideshow() {
        Feedback.tap()
        if let task = slideshowTask {
            task.cancel()
            slideshowTask = nil
            return
        }
        guard cast.isConnected else { showDevices = true; return }
        AppAnalytics.log("slideshow_started", ["count": photos.count])
        slideshowTask = Task {
            var order = Array(photos.indices)
            if settings.slideshowShuffle { order.shuffle() }
            repeat {
                for index in order {
                    if Task.isCancelled { return }
                    await show(index)
                    try? await Task.sleep(for: .seconds(settings.slideshowInterval))
                }
            } while settings.slideshowLoop && !Task.isCancelled
            slideshowTask = nil
        }
    }
}

struct PickedPhoto: Identifiable {
    let id = UUID()
    let item: PhotosPickerItem
    let thumbnail: UIImage?
}
