import Foundation
import Network

/// Talks to the Default Media Receiver on a Chromecast / Google TV / Android TV.
final class ChromecastPlayer: TVPlayer {
    static let defaultMediaReceiver = "CC1AD845"

    let device: TVDevice
    var onStatus: ((PlaybackStatus) -> Void)?
    var onDisconnect: ((String?) -> Void)?

    private let channel: CastChannel
    private let lock = NSLock()
    private var requestId = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var transportId: String?
    private var sessionId: String?
    private var mediaSessionId: Int?
    private var status = PlaybackStatus()

    init(device: TVDevice) {
        self.device = device
        self.channel = CastChannel(endpoint: device.endpoint ?? .hostPort(host: "0.0.0.0", port: 8009))
        channel.onMessage = { [weak self] in self?.handle($0) }
        channel.onStateChange = { [weak self] state in self?.handle(state) }
    }

    func connect() async throws {
        if channel.state == .ready { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock(); readyContinuation = continuation; lock.unlock()
            channel.connect()
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.finishReady(with: CastError.timeout)
            }
        }
    }

    func load(_ media: CastMedia) async throws {
        try await connect()
        let transport = try await ensureReceiverApp()
        var mediaInfo: [String: Any] = [
            "contentId": media.url.absoluteString,
            "contentUrl": media.url.absoluteString,
            "contentType": media.contentType,
            "streamType": media.isLive ? "LIVE" : "BUFFERED",
            "metadata": ChromecastPlayer.metadata(for: media)
        ]
        if media.fragmentedMP4 {
            mediaInfo["hlsSegmentFormat"] = "fmp4"
            mediaInfo["hlsVideoSegmentFormat"] = "fmp4"
        }
        var payload: [String: Any] = [
            "type": "LOAD",
            "media": mediaInfo,
            "autoplay": media.autoplay
        ]
        // A live stream must start at "now". Sending a start time (even 0)
        // makes some TVs begin at the oldest part of the stream.
        if !media.isLive { payload["currentTime"] = media.startTime }
        let response = try await request(destination: transport, namespace: CastNamespace.media, payload: payload, timeout: 20)
        let type = response["type"] as? String ?? ""
        if type != "MEDIA_STATUS" {
            DiagnosticsLog.shared.add("load failed: \(type) \(response["reason"] as? String ?? "")")
            throw CastError.loadFailed(response["reason"] as? String ?? type)
        }
    }

    static func metadata(for media: CastMedia) -> [String: Any] {
        var metadata: [String: Any] = ["metadataType": 0, "title": media.title]
        if media.contentType.hasPrefix("audio") {
            metadata["metadataType"] = 3
            if let artist = media.artist { metadata["artist"] = artist }
        }
        if let image = media.imageURL {
            metadata["images"] = [["url": image.absoluteString]]
        }
        return metadata
    }

    func play() { sendMedia(["type": "PLAY"]) }
    func pause() { sendMedia(["type": "PAUSE"]) }
    func seek(to seconds: Double) { sendMedia(["type": "SEEK", "currentTime": seconds]) }

    func setVolume(_ level: Double) {
        let clamped = min(max(level, 0), 1)
        channel.send(CastMessage(destinationId: "receiver-0", namespace: CastNamespace.receiver, json: [
            "type": "SET_VOLUME", "requestId": nextRequestId(), "volume": ["level": clamped]
        ]))
    }

    func stopPlayback() {
        lock.lock(); let session = sessionId; lock.unlock()
        if let session {
            channel.send(CastMessage(destinationId: "receiver-0", namespace: CastNamespace.receiver, json: [
                "type": "STOP", "requestId": nextRequestId(), "sessionId": session
            ]))
        }
        lock.lock(); transportId = nil; sessionId = nil; mediaSessionId = nil; lock.unlock()
    }

    func disconnect() {
        channel.close()
    }

    func resume() async -> Bool {
        do {
            try await connect()
            let receiver = try await request(destination: "receiver-0", namespace: CastNamespace.receiver, payload: ["type": "GET_STATUS"], timeout: 8)
            guard let transport = adopt(receiverStatus: receiver) else { return false }
            // The answer goes through handle(), which picks up the media session.
            _ = try await request(destination: transport, namespace: CastNamespace.media, payload: ["type": "GET_STATUS"], timeout: 8)
            lock.lock(); let media = mediaSessionId; lock.unlock()
            return media != nil && !status.hasEnded
        } catch {
            DiagnosticsLog.shared.add("resume failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private

    private func nextRequestId() -> Int {
        lock.lock(); defer { lock.unlock() }
        requestId += 1
        return requestId
    }

    private func sendMedia(_ payload: [String: Any]) {
        lock.lock()
        let transport = transportId
        let media = mediaSessionId
        lock.unlock()
        guard let transport, let media else { return }
        var payload = payload
        payload["requestId"] = nextRequestId()
        payload["mediaSessionId"] = media
        channel.send(CastMessage(destinationId: transport, namespace: CastNamespace.media, json: payload))
    }

    private func ensureReceiverApp() async throws -> String {
        lock.lock(); let existing = transportId; lock.unlock()
        if let existing { return existing }
        // Reuse the player if the TV is already running it.
        let statusResponse = try await request(destination: "receiver-0", namespace: CastNamespace.receiver, payload: ["type": "GET_STATUS"], timeout: 8)
        if let transport = adopt(receiverStatus: statusResponse) { return transport }
        DiagnosticsLog.shared.add("cast: launching player on TV")
        let response = try await request(destination: "receiver-0", namespace: CastNamespace.receiver, payload: [
            "type": "LAUNCH", "appId": ChromecastPlayer.defaultMediaReceiver
        ], timeout: 20)
        if let transport = adopt(receiverStatus: response) { return transport }
        throw CastError.launchFailed(response["reason"] as? String ?? (response["type"] as? String ?? "unknown"))
    }

    private func adopt(receiverStatus: [String: Any]) -> String? {
        guard let status = receiverStatus["status"] as? [String: Any] else { return nil }
        updateVolume(from: status)
        let apps = status["applications"] as? [[String: Any]] ?? []
        guard let app = apps.first(where: { $0["appId"] as? String == ChromecastPlayer.defaultMediaReceiver }),
              let transport = app["transportId"] as? String else { return nil }
        lock.lock()
        transportId = transport
        sessionId = app["sessionId"] as? String
        lock.unlock()
        channel.send(CastMessage(destinationId: transport, namespace: CastNamespace.connection, json: ["type": "CONNECT"]))
        return transport
    }

    private func request(destination: String, namespace: String, payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let id = nextRequestId()
        var payload = payload
        payload["requestId"] = id
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock(); pending[id] = continuation; lock.unlock()
            channel.send(CastMessage(destinationId: destination, namespace: namespace, json: payload))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.resolve(id: id, with: .failure(CastError.timeout))
            }
        }
    }

    private func resolve(id: Int, with result: Result<[String: Any], Error>) {
        lock.lock()
        let continuation = pending.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(with: result)
    }

    private func finishReady(with error: Error?) {
        lock.lock()
        let continuation = readyContinuation
        readyContinuation = nil
        lock.unlock()
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    private func handle(_ state: CastChannel.State) {
        switch state {
        case .ready:
            finishReady(with: nil)
        case .failed(let reason):
            DiagnosticsLog.shared.add("cast channel failed: \(reason)")
            finishReady(with: CastError.launchFailed(reason))
            failAll(CastError.notConnected)
            DispatchQueue.main.async { self.onDisconnect?(reason) }
        case .closed:
            finishReady(with: CastError.notConnected)
            failAll(CastError.notConnected)
            DispatchQueue.main.async { self.onDisconnect?(nil) }
        default:
            break
        }
    }

    private func failAll(_ error: Error) {
        lock.lock()
        let all = pending
        pending.removeAll()
        transportId = nil
        sessionId = nil
        mediaSessionId = nil
        lock.unlock()
        all.values.forEach { $0.resume(throwing: error) }
    }

    private func handle(_ message: CastMessage) {
        guard let json = message.json else { return }
        let type = json["type"] as? String ?? ""
        if message.namespace == CastNamespace.connection, type == "CLOSE" {
            if message.sourceId != "receiver-0" {
                lock.lock(); transportId = nil; mediaSessionId = nil; lock.unlock()
            }
            return
        }
        if type == "RECEIVER_STATUS", let receiver = json["status"] as? [String: Any] {
            updateVolume(from: receiver)
            let apps = receiver["applications"] as? [[String: Any]] ?? []
            if !apps.contains(where: { $0["appId"] as? String == ChromecastPlayer.defaultMediaReceiver }) {
                lock.lock()
                let hadPlayer = transportId != nil
                transportId = nil; sessionId = nil; mediaSessionId = nil
                lock.unlock()
                if hadPlayer {
                    // The player was closed on the TV (Home button, other app, TV off).
                    status.state = .idle
                    status.idleReason = PlaybackStatus.playerClosed
                    DiagnosticsLog.shared.add("tv: player closed")
                    publish()
                }
            }
        }
        if type == "MEDIA_STATUS", let list = json["status"] as? [[String: Any]], let first = list.first {
            updateMedia(from: first)
        }
        if let id = json["requestId"] as? Int, id != 0 {
            resolve(id: id, with: .success(json))
        }
    }

    private func updateVolume(from status: [String: Any]) {
        guard let volume = status["volume"] as? [String: Any] else { return }
        if let level = volume["level"] as? Double { self.status.volume = level }
        if let muted = volume["muted"] as? Bool { self.status.isMuted = muted }
        publish()
    }

    private func updateMedia(from media: [String: Any]) {
        if let id = media["mediaSessionId"] as? Int {
            lock.lock(); mediaSessionId = id; lock.unlock()
        }
        let previous = status.state
        status.idleReason = media["idleReason"] as? String
        switch (media["playerState"] as? String ?? "").uppercased() {
        case "PLAYING": status.state = .playing
        case "PAUSED": status.state = .paused
        case "BUFFERING", "LOADING": status.state = .buffering
        default: status.state = .idle
        }
        if status.state != previous || status.idleReason != nil {
            DiagnosticsLog.shared.add("tv: \(status.state.rawValue)\(status.idleReason.map { " (\($0))" } ?? "")")
        }
        if let time = media["currentTime"] as? Double { status.currentTime = time }
        if let info = media["media"] as? [String: Any], let duration = info["duration"] as? Double, duration > 0 {
            status.duration = duration
        }
        publish()
    }

    private func publish() {
        let snapshot = status
        DispatchQueue.main.async { self.onStatus?(snapshot) }
    }
}
