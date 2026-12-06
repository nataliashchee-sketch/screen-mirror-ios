import Foundation
import Network
import Observation

/// Finds Chromecast / Google TV / Android TV devices (Bonjour) and DLNA TVs (SSDP)
/// on the local Wi-Fi network.
@MainActor
@Observable
final class DeviceDiscovery {
    private(set) var devices: [TVDevice] = []
    private(set) var isScanning = false
    /// True when iOS blocked local network access (permission denied).
    private(set) var localNetworkDenied = false

    private var browser: NWBrowser?
    private var extraBrowsers: [NWBrowser] = []
    private var bonjourOther: [String: TVDevice] = [:]

    /// Other Bonjour services that smart TVs advertise. Shown only when the
    /// same TV was not found as Chromecast or DLNA, with a hint to use mirroring via DLNA.
    static let tvServiceTypes = ["_samsungmsf._tcp", "_airplay._tcp", "_androidtvremote2._tcp"]
    private var castDevices: [String: TVDevice] = [:]
    private var dlnaDevices: [String: TVDevice] = [:]
    private var manualDevices: [String: TVDevice] = [:]
    private let ssdp = SSDPDiscovery()
    private var stopTask: Task<Void, Never>?

    init() {
        ssdp.onDevice = { [weak self] device in
            Task { @MainActor in
                self?.dlnaDevices[device.id] = device
                self?.publish()
            }
        }
    }

    func start() {
        stopTask?.cancel()
        isScanning = true
        startBonjour()
        ssdp.search()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.isScanning = false
        }
    }

    func refresh() {
        extraBrowsers.forEach { $0.cancel() }
        extraBrowsers.removeAll()
        browser?.cancel()
        browser = nil
        castDevices.removeAll()
        dlnaDevices.removeAll()
        publish()
        start()
    }

    func stop() {
        extraBrowsers.forEach { $0.cancel() }
        extraBrowsers.removeAll()
        browser?.cancel()
        browser = nil
        isScanning = false
    }

    func addManual(_ device: TVDevice) {
        manualDevices[device.id] = device
        publish()
    }

    func device(withID id: String) -> TVDevice? {
        devices.first(where: { $0.id == id })
    }

    private func startBonjour() {
        guard browser == nil else { return }
        startExtraBrowsers()
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .waiting(let error), .failed(let error):
                    if case .dns(let code) = error, code == -65570 /* kDNSServiceErr_PolicyDenied */ {
                        self.localNetworkDenied = true
                    }
                case .ready:
                    self.localNetworkDenied = false
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func startExtraBrowsers() {
        extraBrowsers.forEach { $0.cancel() }
        extraBrowsers = DeviceDiscovery.tvServiceTypes.map { type in
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: NWParameters())
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in self?.updateOther(type: type, results) }
            }
            browser.start(queue: .main)
            return browser
        }
    }

    /// Names of TVs seen through other Bonjour services (used to help the user).
    private(set) var otherTVNames: [String] = []
    /// Android TV devices that offer the remote-control service.
    private(set) var remoteCapable: [String: NWEndpoint] = [:]

    private func updateOther(type: String, _ results: Set<NWBrowser.Result>) {
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            bonjourOther[type + name] = TVDevice(id: type + name, name: name, model: "", kind: .dlna, endpoint: result.endpoint, controlURL: nil)
            if type == "_androidtvremote2._tcp" { remoteCapable[name] = result.endpoint }
        }
        otherTVNames = Array(Set(bonjourOther.values.map(\.name))).sorted()
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [String: TVDevice] = [:]
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            var txt: [String: String] = [:]
            if case let .bonjour(record) = result.metadata {
                txt = record.dictionary
            }
            let id = "cast-" + (txt["id"] ?? name)
            found[id] = TVDevice(
                id: id,
                name: txt["fn"] ?? name,
                model: txt["md"] ?? "",
                kind: .chromecast,
                endpoint: result.endpoint,
                controlURL: nil
            )
        }
        castDevices = found
        publish()
    }

    private func publish() {
        let all = Array(castDevices.values) + Array(dlnaDevices.values) + Array(manualDevices.values)
        var unique: [String: TVDevice] = [:]
        for device in all { unique[device.id] = device }
        devices = unique.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
