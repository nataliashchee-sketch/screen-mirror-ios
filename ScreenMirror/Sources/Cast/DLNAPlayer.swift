import Foundation

/// Plays media on DLNA / UPnP TVs (Samsung, LG, Sony, Philips, ...) with SOAP commands.
final class DLNAPlayer: TVPlayer {
    let device: TVDevice
    var onStatus: ((PlaybackStatus) -> Void)?
    var onDisconnect: ((String?) -> Void)?

    private var pollTimer: Timer?
    private var status = PlaybackStatus()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config)
    }()

    init(device: TVDevice) {
        self.device = device
    }

    func connect() async throws {
        guard device.controlURL != nil else { throw CastError.notConnected }
    }

    func load(_ media: CastMedia) async throws {
        guard let control = device.controlURL else { throw CastError.notConnected }
        _ = try? await soap(control, service: "AVTransport", action: "Stop", arguments: [("InstanceID", "0")])
        let metadata = DLNAPlayer.didl(for: media)
        _ = try await soap(control, service: "AVTransport", action: "SetAVTransportURI", arguments: [
            ("InstanceID", "0"),
            ("CurrentURI", media.url.absoluteString),
            ("CurrentURIMetaData", metadata)
        ])
        if media.autoplay {
            _ = try await soap(control, service: "AVTransport", action: "Play", arguments: [("InstanceID", "0"), ("Speed", "1")])
        }
        if media.startTime > 1 { seek(to: media.startTime) }
        await MainActor.run { self.startPolling() }
    }

    func play() { fire("Play", [("InstanceID", "0"), ("Speed", "1")]) }
    func pause() { fire("Pause", [("InstanceID", "0")]) }

    func seek(to seconds: Double) {
        fire("Seek", [("InstanceID", "0"), ("Unit", "REL_TIME"), ("Target", DLNAPlayer.timeString(seconds))])
    }

    func setVolume(_ level: Double) {
        guard let rendering = device.renderingURL else { return }
        let value = Int((min(max(level, 0), 1) * 100).rounded())
        Task { _ = try? await soap(rendering, service: "RenderingControl", action: "SetVolume", arguments: [
            ("InstanceID", "0"), ("Channel", "Master"), ("DesiredVolume", "\(value)")
        ]) }
        status.volume = level
        onStatus?(status)
    }

    func stopPlayback() {
        fire("Stop", [("InstanceID", "0")])
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func disconnect() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - SOAP

    private func fire(_ action: String, _ arguments: [(String, String)]) {
        guard let control = device.controlURL else { return }
        Task { _ = try? await soap(control, service: "AVTransport", action: action, arguments: arguments) }
    }

    @discardableResult
    private func soap(_ url: URL, service: String, action: String, arguments: [(String, String)]) async throws -> String {
        let serviceType = "urn:schemas-upnp-org:service:\(service):1"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(DLNAPlayer.envelope(action: action, serviceType: serviceType, arguments: arguments).utf8)
        let (data, response) = try await session.data(for: request)
        let text = String(decoding: data, as: UTF8.self)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw CastError.loadFailed("HTTP \(http.statusCode)")
        }
        return text
    }

    static func envelope(action: String, serviceType: String, arguments: [(String, String)]) -> String {
        let args = arguments.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(serviceType)">\(args)</u:\(action)></s:Body></s:Envelope>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func didl(for media: CastMedia) -> String {
        let upnpClass: String
        if media.contentType.hasPrefix("image") { upnpClass = "object.item.imageItem.photo" }
        else if media.contentType.hasPrefix("audio") { upnpClass = "object.item.audioItem.musicTrack" }
        else { upnpClass = "object.item.videoItem" }
        let protocolInfo = "http-get:*:\(media.contentType):*"
        return """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="1" parentID="0" restricted="1"><dc:title>\(escape(media.title))</dc:title><upnp:class>\(upnpClass)</upnp:class><res protocolInfo="\(protocolInfo)">\(escape(media.url.absoluteString))</res></item></DIDL-Lite>
        """
    }

    static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    static func seconds(from time: String) -> Double {
        let parts = time.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return 0 }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    static func value(of tag: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"), let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) else { return nil }
        return String(xml[start.upperBound..<end.lowerBound])
    }

    // MARK: - Status polling

    @MainActor
    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { await self?.poll() }
        }
    }

    private func poll() async {
        guard let control = device.controlURL else { return }
        if let info = try? await soap(control, service: "AVTransport", action: "GetTransportInfo", arguments: [("InstanceID", "0")]) {
            switch DLNAPlayer.value(of: "CurrentTransportState", in: info) ?? "" {
            case "PLAYING": status.state = .playing
            case "PAUSED_PLAYBACK": status.state = .paused
            case "TRANSITIONING": status.state = .buffering
            default: status.state = .idle
            }
        }
        if let position = try? await soap(control, service: "AVTransport", action: "GetPositionInfo", arguments: [("InstanceID", "0")]) {
            status.currentTime = DLNAPlayer.seconds(from: DLNAPlayer.value(of: "RelTime", in: position) ?? "")
            let duration = DLNAPlayer.seconds(from: DLNAPlayer.value(of: "TrackDuration", in: position) ?? "")
            if duration > 0 { status.duration = duration }
        }
        let snapshot = status
        await MainActor.run { self.onStatus?(snapshot) }
    }
}
