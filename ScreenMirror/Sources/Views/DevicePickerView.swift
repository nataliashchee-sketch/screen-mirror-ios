import SwiftUI

struct DevicePickerView: View {
    @Environment(CastManager.self) private var cast
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if cast.discovery.localNetworkDenied {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Allow Local Network access")
                                    .font(.headline)
                                Text("Screen Mirror needs it to find TVs. Open Settings and turn on Local Network.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button("Open Settings") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                                .font(.subheadline.bold())
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    ForEach(cast.discovery.devices) { device in
                        DeviceRow(device: device)
                    }
                    if cast.discovery.devices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Looking for TVs on your Wi-Fi…")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    }
                } header: {
                    HStack {
                        Text("TVs nearby")
                        Spacer()
                        if cast.discovery.isScanning && !cast.discovery.devices.isEmpty {
                            ProgressView().controlSize(.mini)
                        }
                    }
                } footer: {
                    Text("Your iPhone and TV must be on the same Wi-Fi network.")
                }

                if cast.isConnected {
                    Section {
                        Button(role: .destructive) {
                            cast.disconnect()
                            Feedback.tap()
                        } label: {
                            Label("Disconnect", systemImage: "xmark.circle")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        TroubleshootView()
                    } label: {
                        Label("TV not found?", systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("link.troubleshoot")
                }
            }
            .navigationTitle("Choose TV")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { cast.discovery.refresh() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Feedback.tap()
                        cast.discovery.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(Text("Search again"))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct DeviceRow: View {
    @Environment(CastManager.self) private var cast
    @Environment(\.dismiss) private var dismiss
    let device: TVDevice

    var body: some View {
        Button {
            Feedback.tap()
            Task {
                await cast.connect(to: device)
                if cast.isConnected { dismiss() }
            }
        } label: {
            HStack(spacing: 14) {
                IconBadge(systemName: device.symbolName, color: device.kind == .chromecast ? .blue : .purple, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .foregroundStyle(.primary)
                    Text(device.kindLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if cast.device == device {
                    switch cast.connection {
                    case .connecting:
                        ProgressView()
                    case .connected:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.title3)
                    default:
                        EmptyView()
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("device.\(device.name)")
    }
}
