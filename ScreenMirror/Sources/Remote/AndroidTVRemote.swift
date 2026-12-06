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
    }

    private(set) var phase: Phase = .idle
    private(set) var tvName = ""
    private var pairing: TLSLink?
    private var remote: TLSLink?
    private var host: NWEndpoint.Host?
    private var serviceEndpoint: NWEndpoint?
    private var clientComponents: (modulus: Data, exponent: Data)?

    static let pairedKey = "atvPairedTVs"

    static func isPaired(_ name: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: pairedKey) ?? []).contains(name)
    }

    private static func markPaired(_ name: String) {
        var list = UserDefaults.standard.stringArray(forKey: pairedKey) ?? []
        if !list.contains(name) { list.append(name) }
        UserDefaults.standard.set(list, forKey: pairedKey)
    }

    /// Connects to the TV. If it is not paired yet, the TV shows a code and `phase` becomes `.needsCode`.
    func connect(name: String, endpoint: NWEndpoint) async {
        tvName = name
        serviceEndpoint = endpoint
        phase = .connecting
        do {
            let identity = try ClientCertificate.identity()
            if AndroidTVRemote.isPaired(name), (try? await openRemote(endpoint: endpoint, identity: identity)) != nil {
                return
            }
            try await startPairing(identity: identity, endpoint: endpoint)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        pairing?.close()
        remote?.close()
        pairing = nil
        remote = nil
        phase = .idle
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

    /// Opens a link or app on the TV, for example "https://www.youtube.com".
    func openLink(_ link: String) {
        guard phase == .connected, let remote else { return }
        var writer = ProtoWriter()
        writer.message(90) { $0.string(1, link) }
        remote.send(writer.data)
    }

    // MARK: Pairing

    private func startPairing(identity: SecIdentity, endpoint: NWEndpoint) async throws {
        // Find the TV's address through the remote service, then connect to the pairing port.
        host = await AndroidTVRemote.resolveHost(endpoint)
        guard let host else { throw RemoteError.connection("no address") }

        let link = TLSLink()
        link.onMessage = { [weak self] data in Task { @MainActor in self?.handlePairing(data) } }
        try await link.connect(to: .hostPort(host: host, port: 6467), identity: identity)
        pairing = link
        clientComponents = try ClientCertificate.publicKeyComponents()
        link.send(AndroidTVRemote.outer { $0.message(10) { request in
            request.string(1, "atvremote")
            request.string(2, "Screen Mirror")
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
    }

    private func serverComponents() -> (modulus: Data, exponent: Data)? {
        guard let certificate = pairing?.serverCertificate, let key = SecCertificateCopyKey(certificate) else { return nil }
        return try? ClientCertificate.rsaComponents(of: key)
    }

    private func finishAfterPairing() async {
        guard let serviceEndpoint, let identity = try? ClientCertificate.identity() else { return }
        do {
            try await openRemote(endpoint: serviceEndpoint, identity: identity)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Remote session

    private func openRemote(endpoint: NWEndpoint, identity: SecIdentity) async throws {
        let link = TLSLink()
        link.onMessage = { [weak self] data in Task { @MainActor in self?.handleRemote(data) } }
        link.onClose = { [weak self] _ in Task { @MainActor in if self?.phase == .connected { self?.phase = .idle } } }
        try await link.connect(to: endpoint, identity: identity)
        remote = link
        // Wait briefly for the TV to accept the session.
        for _ in 0..<30 {
            if phase == .connected { return }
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
