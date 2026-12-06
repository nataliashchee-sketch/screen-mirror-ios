import PhotosUI
import SwiftUI

/// Turns the TV into a photo frame with a clock and the weather.
struct PhotoFrameView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var selection: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var index = 0
    @State private var weather: WeatherService.Weather?
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var weatherService = WeatherService()
    @State private var showDevices = false
    @State private var changeMinutes = 1

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                FrameComposition(image: images.isEmpty ? nil : images[index % images.count], date: Date(), weather: settings.frameShowWeather ? weather : nil,
                                 showClock: settings.frameShowClock, celsius: settings.celsius)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            } footer: {
                Text("Preview of what the TV shows")
            }

            Section {
                PhotosPicker(selection: $selection, maxSelectionCount: 100, matching: .images) {
                    Label(images.isEmpty ? "Choose Photos" : "Photos: \(images.count)", systemImage: "photo.stack")
                }
                Picker(selection: $changeMinutes) {
                    ForEach([1, 5, 10, 30, 60], id: \.self) { Text(SleepTimerMenu.label($0)).tag($0) }
                } label: {
                    Label("Change photo every", systemImage: "clock.arrow.circlepath")
                }
                Toggle(isOn: $settings.frameShowClock) { Label("Clock", systemImage: "clock") }
                Toggle(isOn: $settings.frameShowWeather) { Label("Weather", systemImage: "cloud.sun") }
                if settings.frameShowWeather {
                    Picker(selection: $settings.celsius) {
                        Text("°C").tag(true)
                        Text("°F").tag(false)
                    } label: { Label("Units", systemImage: "thermometer.medium") }
                }
            } footer: {
                Text("Weather uses your approximate location once. It is never saved or shared.")
            }

            Section {
                Button {
                    running ? stop() : start()
                } label: {
                    Label(running ? "Stop Photo Frame" : "Start Photo Frame", systemImage: running ? "stop.fill" : "photo.artframe")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("button.frame")
            }
        }
        .navigationTitle("Photo Frame")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, items in
            Task {
                var loaded: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let jpeg = MediaPreparer.jpeg(from: data, maxSize: 1920), let image = UIImage(data: jpeg) {
                        loaded.append(image)
                    }
                }
                images = loaded
                index = 0
            }
        }
        .task {
            if settings.frameShowWeather { weather = await weatherService.current() }
        }
        .onDisappear { stop() }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private func start() {
        guard cast.isConnected else { showDevices = true; return }
        running = true
        Feedback.success()
        AppAnalytics.log("frame_started")
        task = Task {
            var tick = 0
            while !Task.isCancelled {
                if tick > 0, tick % 30 == 0, settings.frameShowWeather {
                    weather = await weatherService.current()
                }
                if tick > 0, !images.isEmpty, tick % changeMinutes == 0 { index += 1 }
                await sendFrame()
                tick += 1
                // Refresh every minute so the clock stays right.
                let seconds = 60 - Calendar.current.component(.second, from: Date())
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        if running, cast.activity == .frame { cast.stopCasting() }
        running = false
    }

    private func sendFrame() async {
        let view = FrameComposition(image: images.isEmpty ? nil : images[index % images.count], date: Date(),
                                    weather: settings.frameShowWeather ? weather : nil, showClock: settings.frameShowClock, celsius: settings.celsius)
            .frame(width: 1920, height: 1080)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.uiImage, let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
        let file = MediaPreparer.tempDirectory.appendingPathComponent("frame-\(UUID().uuidString.prefix(8)).jpg")
        try? jpeg.write(to: file)
        guard let url = MediaServer.shared.publish(file: file, contentType: "image/jpeg") else { return }
        await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: String(localized: "Photo Frame")), as: .frame)
    }
}

/// What the TV shows in photo frame mode.
struct FrameComposition: View {
    let image: UIImage?
    let date: Date
    let weather: WeatherService.Weather?
    let showClock: Bool
    let celsius: Bool

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 1920
            ZStack(alignment: .bottomLeading) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    LinearGradient(colors: [.indigo, .purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom) {
                    if showClock {
                        VStack(alignment: .leading, spacing: 4 * unit) {
                            Text(date, format: .dateTime.hour().minute())
                                .font(.system(size: 160 * unit, weight: .thin, design: .rounded))
                            Text(date, format: .dateTime.weekday(.wide).day().month(.wide))
                                .font(.system(size: 40 * unit, weight: .medium, design: .rounded))
                        }
                    }
                    Spacer()
                    if let weather {
                        HStack(spacing: 16 * unit) {
                            Image(systemName: weather.symbol).symbolRenderingMode(.multicolor)
                            Text(weather.text(celsius: celsius))
                        }
                        .font(.system(size: 72 * unit, weight: .light, design: .rounded))
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 8 * unit)
                .padding(70 * unit)
            }
        }
    }
}
