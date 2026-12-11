import Foundation
import Network

/// A TLS connection to a Chromecast / Google TV on port 8009 that sends and
/// receives Cast v2 messages and keeps the connection alive with heartbeats.
final class CastChannel {
    enum State: Equatable {
        case idle
        case connecting
        case ready
        case failed(String)
        case closed
    }

    var onMessage: ((CastMessage) -> Void)?
    var onStateChange: ((State) -> Void)?

    private let endpoint: NWEndpoint
    private let queue = DispatchQueue(label: "cast.channel")
    private var connection: NWConnection?
    private var heartbeat: DispatchSourceTimer?
    private var buffer = Data()
    /// When the TV last sent anything. A TV that is switched off at the plug
    /// never closes the connection, so silence means it is gone.
    private var lastHeard = Date()
    static let silenceLimit: TimeInterval = 20
    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    init(endpoint: NWEndpoint) {
        self.endpoint = endpoint
    }

    func connect() {
        queue.async { [self] in
            guard connection == nil else { return }
            let tls = NWProtocolTLS.Options()
            // Cast devices use a self-signed certificate.
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in
                complete(true)
            }, queue)
            let tcp = NWProtocolTCP.Options()
            tcp.enableKeepalive = true
            tcp.connectionTimeout = 8
            let params = NWParameters(tls: tls, tcp: tcp)
            let connection = NWConnection(to: endpoint, using: params)
            connection.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.lastHeard = Date()
                    self.state = .ready
                    self.send(CastMessage(destinationId: "receiver-0", namespace: CastNamespace.connection, json: ["type": "CONNECT"]))
                    self.startHeartbeat()
                    self.receive()
                case .failed(let error):
                    self.state = .failed(error.localizedDescription)
                    self.teardown()
                case .waiting(let error):
                    self.state = .failed(error.localizedDescription)
                case .cancelled:
                    if case .failed = self.state {} else { self.state = .closed }
                default:
                    break
                }
            }
            state = .connecting
            self.connection = connection
            connection.start(queue: queue)
        }
    }

    func send(_ message: CastMessage) {
        queue.async { [weak self] in
            self?.connection?.send(content: message.framed(), completion: .contentProcessed { _ in })
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            self.state = .closed
            self.teardown()
        }
    }

    private func teardown() {
        heartbeat?.cancel()
        heartbeat = nil
        connection?.cancel()
        connection = nil
        buffer.removeAll()
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastHeard) > CastChannel.silenceLimit {
                self.state = .failed(String(localized: "The TV stopped answering."))
                self.teardown()
                return
            }
            self.send(CastMessage(destinationId: "receiver-0", namespace: CastNamespace.heartbeat, json: ["type": "PING"]))
        }
        timer.resume()
        heartbeat = timer
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data); self.drain() }
            if isComplete || error != nil {
                if let error { self.state = .failed(error.localizedDescription) } else { self.state = .closed }
                self.teardown()
                return
            }
            self.receive()
        }
    }

    private func drain() {
        for message in CastChannel.extractMessages(from: &buffer) {
            lastHeard = Date()
            if message.namespace == CastNamespace.heartbeat, message.json?["type"] as? String == "PING" {
                send(CastMessage(destinationId: message.sourceId, namespace: CastNamespace.heartbeat, json: ["type": "PONG"]))
                continue
            }
            onMessage?(message)
        }
    }

    /// Splits length-prefixed frames out of the buffer.
    static func extractMessages(from buffer: inout Data) -> [CastMessage] {
        var messages: [CastMessage] = []
        while buffer.count >= 4 {
            let start = buffer.startIndex
            let length = buffer[start..<(start + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard buffer.count >= 4 + length else { break }
            let body = buffer[(start + 4)..<(start + 4 + length)]
            if let message = CastMessage.decode(Data(body)) { messages.append(message) }
            buffer = Data(buffer[(start + 4 + length)...])
        }
        return messages
    }
}
