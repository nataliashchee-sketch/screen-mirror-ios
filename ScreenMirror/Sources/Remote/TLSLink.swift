import Foundation
import Network
import Security

/// TLS connection with our client certificate that exchanges varint-framed protobuf messages.
final class TLSLink {
    var onMessage: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    private(set) var serverCertificate: SecCertificate?
    private(set) var resolvedHost: NWEndpoint.Host?

    private let queue = DispatchQueue(label: "atv.tls")
    private var connection: NWConnection?
    private var buffer = Data()

    /// Connects, giving up after `timeout` seconds (a TV that accepts the
    /// connection but never finishes the secure handshake would otherwise
    /// leave the app waiting forever).
    func connect(to endpoint: NWEndpoint, identity: SecIdentity, timeout: TimeInterval = 10) async throws {
        let tls = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            if let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let first = chain.first {
                self?.serverCertificate = first
            }
            complete(true)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: tls, tcp: tcp))
        self.connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            queue.asyncAfter(deadline: .now() + timeout) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(throwing: RemoteError.connection(String(localized: "the TV did not answer")))
                connection.cancel()
            }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint { self?.resolvedHost = host }
                    if !resumed { resumed = true; continuation.resume() }
                    self?.receive()
                case .failed(let error), .waiting(let error):
                    if !resumed { resumed = true; continuation.resume(throwing: RemoteError.connection(error.localizedDescription)) }
                    else { self?.onClose?(error) }
                    connection.cancel()
                case .cancelled:
                    if !resumed { resumed = true; continuation.resume(throwing: RemoteError.connection("cancelled")) }
                    self?.onClose?(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ message: Data) {
        connection?.send(content: VarintFraming.frame(message), completion: .contentProcessed { _ in })
    }

    func close() {
        connection?.cancel()
        connection = nil
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data {
                self.buffer.append(data)
                for message in VarintFraming.extract(from: &self.buffer) { self.onMessage?(message) }
            }
            if isComplete || error != nil {
                self.onClose?(error)
                return
            }
            self.receive()
        }
    }
}
