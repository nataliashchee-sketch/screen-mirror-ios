import SwiftUI

struct PartyModeView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var party = PartySession()
    @State private var showDevices = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if party.isRunning, let qr = party.qrImage() {
                    VStack(spacing: 12) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 240)
                            .padding(16)
                            .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        Text("Guests scan this code with their phone camera")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("They must be on the same Wi-Fi. Photos they send appear on the TV.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if let url = party.pageURL {
                            Text(url.absoluteString).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                    Toggle("Show new photos automatically", isOn: $party.autoShow)
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if !party.photos.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], spacing: 6) {
                            ForEach(party.photos) { photo in
                                Button {
                                    Task { await party.show(photo, cast: cast) }
                                } label: {
                                    Color(.secondarySystemFill)
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay { if let thumb = photo.thumbnail { Image(uiImage: thumb).resizable().scaledToFill() } }
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(alignment: .bottomLeading) {
                                            Text(photo.sender).font(.caption2.bold()).foregroundStyle(.white)
                                                .padding(4).shadow(radius: 2)
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button("End Party", role: .destructive) { party.stop() }
                        .buttonStyle(.bordered)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "party.popper.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.tint)
                            .symbolRenderingMode(.hierarchical)
                        Text("Party Mode").font(.title.bold())
                        Text("Friends send photos from their phones to your TV. No app needed: they just scan a QR code.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 30)
                    Button {
                        guard cast.isConnected else { showDevices = true; return }
                        party.start(cast: cast, interval: settings.slideshowInterval)
                        Feedback.success()
                    } label: {
                        Label("Start Party", systemImage: "qrcode")
                    }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("button.party")
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Party Mode")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { party.stop() }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }
}
