import CryptoKit
import Foundation
import Network
import Observation

/// Remote control for Android TV / Google TV (Xiaomi, Sony, TCL, Philips, Chromecast with Google TV).
/// Pairing on port 6467, commands on port 6466, using the Android TV Remote v2 protocol.
@MainActor
@Observable
final class AndroidTVRemote {
    enum Phase: Equatable {
        case idle
        case connecting
        case needsCode
        case pairing
        case connected
        case failed(String)
    }

    enum Key: Int {
        case home = 3, back = 4, up = 19, down = 20, left = 21, right = 22, center = 23
        case volumeUp = 24, volumeDown = 25, power = 26, menu = 82, playPause = 85
        case next = 87, previous = 88, mute = 164, channelUp = 166, channelDown = 167
        case settings = 176, assistant = 219, input = 178
        case digit0 = 7, digit1 = 8, digit2 = 9, digit3 = 10, digit4 = 11
        case digit5 = 12, digit6 = 13, digit7 = 14, digit8 = 15, digit9 = 16
        case rewind = 89, fastForward = 90, guide = 172, info = 165

        static func digit(_ number: Int) -> Key {
            Key(rawValue: 7 + min(max(number, 0), 9)) ?? .digit0
        }
    }

    /// One remote for the whole app, so the connection stays open between screens.
    static let shared = AndroidTVRemote()

    private(set) var phase: Phase = .idle
    private(set) var tvName = ""
    private var pairing: TLSLink?
    private var remote: TLSLink?
    private var host: NWEndpoint.Host?
    private var serviceEndpoint: NWEndpoint?
    private var clientComponents: (modulus: Data, exponent: Data)?
    /// Changes with every new attempt, so a timer from an old attempt does nothing.
    private var attempt = 0

    static let pairedKey = "atvPairedTVs"

    /// A pretend connected remote for App Store screenshots.
    func showDemo(name: String) {
        tvName = name
        phase = .connected
    }

    static func isPaired(_ name: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: pairedKey) ?? []).contains(name)
    }

    private static func markPaired(_ name: String) {
        var list = UserDefaults.standard.stringArray(forKey: pairedKey) ?? []
        if !list.contains(name) { list.append(name) }
        UserDefaults.standard.set(list, forKey: pairedKey)
    }

    /// The TV the remote talked to last, so widgets and Control Center can
    /// reach it right away, before the TV is found on the network again.
    static func rememberLast(name: String, host: NWEndpoint.Host?) {
        UserDefaults.standard.set(name, forKey: "atvLastName")
        if let host { UserDefaults.standard.set("\(host)", forKey: "atvLastHost") }
    }

    static var lastTV: (name: String, endpoint: NWEndpoint)? {
        guard let name = UserDefaults.standard.string(forKey: "atvLastName"), isPaired(name),
              let host = UserDefaults.standard.string(forKey: "atvLastHost"), !host.isEmpty else { return nil }
        return (name, .hostPort(host: NWEndpoint.Host(host), port: 6466))
    }

    static func forgetPairing(_ name: String) {
        let list = (UserDefaults.standard.stringArray(forKey: pairedKey) ?? []).filter { $0 != name }
        UserDefaults.standard.set(list, forKey: pairedKey)
    }

    /// Connects to the TV. If it is not paired yet, the TV shows a code and `phase` becomes `.needsCode`.
    /// Every step has a time limit, so the spinner never turns forever.
    func connect(name: String, endpoint: NWEndpoint, allowPairing: Bool = true) async {
        if phase == .connecting || phase == .pairing { return }
        closeLinks()
        attempt += 1
        let current = attempt
        tvName = name
        serviceEndpoint = endpoint
        phase = .connecting
        log("connect")
        do {
            let identity = try ClientCertificate.identity()
            // Find the TV's address once and use it for both ports.
            host = await AndroidTVRemote.resolveHost(endpoint)
            guard current == attempt else { return }
            log(host == nil ? "address not found, using Bonjour" : "address found")
            if AndroidTVRemote.isPaired(name) {
                do {
                    try await openRemote(identity: identity)
                    return
                } catch {
                    guard current == attempt else { return }
                    log("paired connection failed: \(error.localizedDescription), pairing again")
                }
            }
            guard allowPairing else {
                phase = .idle
                return
            }
            try await startPairing(identity: identity, attempt: current)
        } catch {
            guard current == attempt else { return }
            log("failed: \(error.localizedDescription)")
            closeLinks()
            phase = .failed(error.localizedDescription)
        }
    }

    /// Forgets the old pairing and starts a new one (the TV shows a new code).
    func pairAgain() async {
        guard let endpoint = serviceEndpoint, !tvName.isEmpty else { return }
        AndroidTVRemote.forgetPairing(tvName)
        phase = .idle
        await connect(name: tvName, endpoint: endpoint)
    }

    func disconnect() {
        attempt += 1
        closeLinks()
        phase = .idle
    }

    private func closeLinks() {
        pairing?.close()
        remote?.close()
        pairing = nil
        remote = nil
    }

    private func log(_ text: String) {
        DiagnosticsLog.shared.add("remote: \(text)")
    }

    private var remoteEndpoint: NWEndpoint {
        if let host { return .hostPort(host: host, port: 6466) }
        return serviceEndpoint ?? .hostPort(host: "0.0.0.0", port: 6466)
    }

    /// Fails the attempt if the TV doesn't move on within `seconds`.
    private func failIfStillWaiting(_ phases: [Phase], after seconds: Double, attempt current: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, current == self.attempt, phases.contains(self.phase) else { return }
            self.log("timed out in \(self.phase)")
            self.closeLinks()
            self.phase = .failed(String(localized: "The TV did not answer. Make sure it is turned on and try again."))
        }
    }

    func press(_ key: Key) {
        guard phase == .connected, let remote else { return }
        var writer = ProtoWriter()
        writer.message(10) { inject in
            inject.varint(1, key.rawValue)
            inject.varint(2, 3) // SHORT press
        }
        remote.send(writer.data)
        Feedback.tap()
    }

    /// Opens an app on the TV.
    func openApp(_ app: TVApp) {
        openLink(app.link)
        Feedback.tap()
    }

    /// Connects to a TV that was paired before, without asking anything.
    /// Prefers the TV with `preferring` name (usually the one used for casting).
    func connectToKnownTV(_ available: [String: NWEndpoint], preferring name: String?, allowPairing: Bool = true) async {
        if phase == .connected { return }
        let paired = available.filter { AndroidTVRemote.isPaired($0.key) }
        let pick = paired.first(where: { $0.key == name }) ?? paired.first(where: { $0.key == tvName }) ?? paired.first
        if let pick {
            await connect(name: pick.key, endpoint: pick.value, allowPairing: allowPairing)
        } else if let last = AndroidTVRemote.lastTV {
            // Not found on the network yet: try the address that worked last time.
            await connect(name: last.name, endpoint: last.endpoint, allowPairing: false)
        }
    }

    /// Makes sure the remote is connected, for widget and Control Center buttons.
    func ensureConnected(_ available: [String: NWEndpoint]) async -> Bool {
        if phase == .connected { return true }
        if phase == .connecting || phase == .pairing {
            for _ in 0..<40 where phase == .connecting {
                try? await Task.sleep(for: .milliseconds(250))
            }
            return phase == .connected
        }
        await connectToKnownTV(available, preferring: nil, allowPairing: false)
        return phase == .connected
    }

    /// Opens a link or app on the TV, for example "https://www.youtube.com".
    func openLink(_ link: String) {
        guard phase == .connected, let remote else { return }
        var writer = ProtoWriter()
        writer.message(90) { $0.string(1, link) }
        remote.send(writer.data)
    }

    // MARK: Pairing

    private func startPairing(identity: SecIdentity, attempt current: Int) async throws {
        guard let host else { throw RemoteError.connection(String(localized: "the TV did not answer")) }
        log("pairing")
        let link = TLSLink()
        link.onMessage = { [weak self] data in Task { @MainActor in self?.handlePairing(data) } }
        link.onClose = { [weak self] _ in
            Task { @MainActor in
                guard let self, current == self.attempt, self.phase == .connecting || self.phase == .pairing else { return }
                self.log("pairing connection closed")
                self.phase = .failed(String(localized: "The TV did not answer. Make sure it is turned on and try again."))
            }
        }
        try await link.connect(to: .hostPort(host: host, port: 6467), identity: identity)
        guard current == attempt else { link.close(); return }
        pairing = link
        // The TV should show the code within a few seconds.
        failIfStillWaiting([.connecting], after: 15, attempt: current)
        clientComponents = try ClientCertificate.publicKeyComponents()
        link.send(AndroidTVRemote.outer { $0.message(10) { request in
            request.string(1, "atvremote")
            request.string(2, "TV Cast")
        } })
    }

    private func handlePairing(_ data: Data) {
        guard let outer = ProtoFields(data) else { return }
        if let status = outer.varints[2], status != 200 {
            phase = .failed(String(localized: "The TV refused pairing (\(status))."))
            return
        }
        if outer.blobs[11] != nil {
            // PairingRequestAck → send our options (6-character hex code, we enter it).
            pairing?.send(AndroidTVRemote.outer { $0.message(20) { options in
                options.message(1) { encoding in encoding.varint(1, 3); encoding.varint(2, 6) }
                options.varint(3, 1)
            } })
        } else if outer.blobs[20] != nil {
            pairing?.send(AndroidTVRemote.outer { $0.message(30) { configuration in
                configuration.message(1) { encoding in encoding.varint(1, 3); encoding.varint(2, 6) }
                configuration.varint(2, 1)
            } })
        } else if outer.blobs[31] != nil {
            log("code shown on TV")
            phase = .needsCode
        } else if outer.blobs[41] != nil {
            AndroidTVRemote.markPaired(tvName)
            pairing?.close()
            pairing = nil
            Task { await finishAfterPairing() }
        }
    }

    /// Sends the code shown on the TV.
    func submit(code: String) {
        let hex = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard hex.count == 6, let codeBytes = Data(hexString: hex),
              let client = clientComponents, let server = serverComponents() else {
            phase = .failed(RemoteError.wrongCode.localizedDescription)
            return
        }
        var hash = SHA256()
        hash.update(data: client.modulus)
        hash.update(data: client.exponent)
        hash.update(data: server.modulus)
        hash.update(data: server.exponent)
        hash.update(data: codeBytes.dropFirst())
        let secret = Data(hash.finalize())
        guard secret.first == codeBytes.first else {
            phase = .needsCode
            Feedback.error()
            return
        }
        phase = .pairing
        pairing?.send(AndroidTVRemote.outer { $0.message(40) { $0.bytes(1, secret) } })
        failIfStillWaiting([.pairing], after: 15, attempt: attempt)
    }

    private func serverComponents() -> (modulus: Data, exponent: Data)? {
        guard let certificate = pairing?.serverCertificate, let key = SecCertificateCopyKey(certificate) else { return nil }
        return try? ClientCertificate.rsaComponents(of: key)
    }

    private func finishAfterPairing() async {
        log("paired")
        let current = attempt
        guard let identity = try? ClientCertificate.identity() else { return }
        // The TV needs a moment after pairing before it accepts the remote.
        try? await Task.sleep(for: .milliseconds(500))
        do {
            try await openRemote(identity: identity)
        } catch {
            guard current == attempt else { return }
            log("open after pairing failed: \(error.localizedDescription)")
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Remote session

    private func openRemote(identity: SecIdentity) async throws {
        log("opening remote")
        let link = TLSLink()
        link.onMessage = { [weak self] data in Task { @MainActor in self?.handleRemote(data) } }
        link.onClose = { [weak self] _ in Task { @MainActor in if self?.phase == .connected { self?.phase = .idle } } }
        do {
            try await link.connect(to: remoteEndpoint, identity: identity, timeout: 8)
        } catch where host != nil && serviceEndpoint != nil {
            // The address may have changed: try the TV's Bonjour name instead.
            log("direct address failed, trying Bonjour")
            try await link.connect(to: serviceEndpoint!, identity: identity, timeout: 8)
        }
        remote = link
        // Wait for the TV to accept the session (slow TVs need a few seconds).
        for _ in 0..<60 {
            if phase == .connected {
                log("connected")
                AndroidTVRemote.rememberLast(name: tvName, host: host)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        if phase != .connected {
            link.close()
            remote = nil
            throw RemoteError.notPaired
        }
    }

    private func handleRemote(_ data: Data) {
        guard let message = ProtoFields(data) else { return }
        if message.blobs[1] != nil {
            // RemoteConfigure → answer with our device info.
            var writer = ProtoWriter()
            writer.message(1) { configure in
                configure.varint(1, 622)
                configure.message(2) { info in
                    info.string(1, "iPhone")
                    info.string(2, "Apple")
                    info.varint(3, 1)
                    info.string(4, "1")
                    info.string(5, "com.brightcast.screenmirror")
                    info.string(6, "1.0")
                }
            }
            remote?.send(writer.data)
        } else if message.blobs[2] != nil {
            var writer = ProtoWriter()
            writer.message(2) { $0.varint(1, 622) }
            remote?.send(writer.data)
            phase = .connected
            Feedback.success()
        } else if let ping = message.blobs[8] {
            let value = ProtoFields(ping)?.varints[1] ?? 0
            var writer = ProtoWriter()
            writer.message(9) { $0.varint(1, value) }
            remote?.send(writer.data)
        } else if message.blobs[3] != nil {
            phase = .failed(String(localized: "The TV reported an error."))
        }
    }

    /// Finds the IP address behind a Bonjour service with a plain TCP connection.
    static func resolveHost(_ endpoint: NWEndpoint) async -> NWEndpoint.Host? {
        if case let .hostPort(host, _) = endpoint { return host }
        let connection = NWConnection(to: endpoint, using: .tcp)
        return await withCheckedContinuation { continuation in
            var resumed = false
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var host: NWEndpoint.Host?
                    if case let .hostPort(resolved, _) = connection.currentPath?.remoteEndpoint { host = resolved }
                    if !resumed { resumed = true; continuation.resume(returning: host) }
                    connection.cancel()
                case .failed, .cancelled:
                    if !resumed { resumed = true; continuation.resume(returning: nil) }
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                if !resumed { resumed = true; continuation.resume(returning: nil) }
                connection.cancel()
            }
        }
    }

    static func outer(_ build: (inout ProtoWriter) -> Void) -> Data {
        var writer = ProtoWriter()
        writer.varint(1, 2)    // protocol_version
        writer.varint(2, 200)  // status OK
        build(&writer)
        return writer.data
    }
}

extension Data {
    init?(hexString: String) {
        var data = Data()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2, limitedBy: hexString.endIndex) ?? hexString.endIndex
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}
