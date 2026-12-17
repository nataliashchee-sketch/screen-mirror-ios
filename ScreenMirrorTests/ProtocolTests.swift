import AVFoundation
import XCTest
@testable import ScreenMirror

final class CastMessageTests: XCTestCase {
    func testRoundTrip() {
        let message = CastMessage(sourceId: "sender-0", destinationId: "receiver-0", namespace: CastNamespace.receiver, payload: "{\"type\":\"GET_STATUS\",\"requestId\":1}")
        let decoded = CastMessage.decode(message.encoded())
        XCTAssertEqual(decoded, message)
    }

    func testKnownEncoding() {
        let message = CastMessage(sourceId: "a", destinationId: "b", namespace: "c", payload: "d")
        // protocol_version=0, source "a", destination "b", namespace "c", payload_type=0, payload "d"
        let expected: [UInt8] = [0x08, 0x00, 0x12, 0x01, 0x61, 0x1A, 0x01, 0x62, 0x22, 0x01, 0x63, 0x28, 0x00, 0x32, 0x01, 0x64]
        XCTAssertEqual([UInt8](message.encoded()), expected)
    }

    func testFramingSplitsMessages() {
        let first = CastMessage(destinationId: "receiver-0", namespace: CastNamespace.heartbeat, json: ["type": "PING"])
        let second = CastMessage(destinationId: "receiver-0", namespace: CastNamespace.connection, json: ["type": "CONNECT"])
        var buffer = first.framed() + second.framed() + Data([0x00, 0x00])
        let messages = CastChannel.extractMessages(from: &buffer)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].json?["type"] as? String, "PING")
        XCTAssertEqual(messages[1].namespace, CastNamespace.connection)
        XCTAssertEqual(buffer.count, 2, "incomplete frame stays in the buffer")
    }

    func testLongPayloadVarint() {
        let payload = String(repeating: "x", count: 1000)
        let message = CastMessage(sourceId: "s", destinationId: "d", namespace: "n", payload: payload)
        XCTAssertEqual(CastMessage.decode(message.encoded())?.payload, payload)
    }
}

final class HTTPServerTests: XCTestCase {
    func testParseRequest() {
        let raw = "GET /media/abc.mp4?x=1 HTTP/1.1\r\nHost: test\r\nRange: bytes=0-99\r\n\r\n"
        let parsed = HTTPServer.parse(Data(raw.utf8))
        XCTAssertEqual(parsed?.request.method, "GET")
        XCTAssertEqual(parsed?.request.path, "/media/abc.mp4")
        XCTAssertEqual(parsed?.request.query["x"], "1")
        XCTAssertEqual(parsed?.request.headers["range"], "bytes=0-99")
    }

    func testIncompleteHeaderReturnsNil() {
        XCTAssertNil(HTTPServer.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)))
    }

    func testBodyWithContentLength() {
        let raw = "POST /config HTTP/1.1\r\nContent-Length: 4\r\n\r\nab"
        let parsed = HTTPServer.parse(Data(raw.utf8))
        XCTAssertEqual(parsed?.missingBody, 2)
    }

    func testRanges() {
        XCTAssertEqual(HTTPServer.parseRange("bytes=0-99", size: 1000), 0...99)
        XCTAssertEqual(HTTPServer.parseRange("bytes=500-", size: 1000), 500...999)
        XCTAssertEqual(HTTPServer.parseRange("bytes=-100", size: 1000), 900...999)
        XCTAssertEqual(HTTPServer.parseRange("bytes=900-5000", size: 1000), 900...999)
        XCTAssertNil(HTTPServer.parseRange("bytes=2000-", size: 1000))
        XCTAssertNil(HTTPServer.parseRange(nil, size: 1000))
    }

    func testServesDataOverLoopback() async throws {
        let server = HTTPServer(port: 18_999) { request in
            request.path == "/hello" ? .text("world") : .notFound
        }
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18999/hello")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "world")

        var request = URLRequest(url: URL(string: "http://127.0.0.1:18999/hello")!)
        request.setValue("bytes=1-2", forHTTPHeaderField: "Range")
        let (partial, partialResponse) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((partialResponse as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(String(decoding: partial, as: UTF8.self), "or")
    }

    func testServesFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("test.bin")
        let bytes = Data((0..<300_000).map { UInt8($0 % 251) })
        try bytes.write(to: file)
        let server = HTTPServer(port: 18_998) { _ in HTTPServer.Response(contentType: "application/octet-stream", body: .file(file)) }
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18998/file")!)
        XCTAssertEqual(data, bytes)
    }
}

final class DLNATests: XCTestCase {
    func testTimeFormatting() {
        XCTAssertEqual(DLNAPlayer.timeString(3725), "1:02:05")
        XCTAssertEqual(DLNAPlayer.seconds(from: "1:02:05"), 3725)
        XCTAssertEqual(DLNAPlayer.seconds(from: "NOT_IMPLEMENTED"), 0)
    }

    func testEnvelopeEscapes() {
        let xml = DLNAPlayer.envelope(action: "SetAVTransportURI", serviceType: "urn:schemas-upnp-org:service:AVTransport:1", arguments: [("CurrentURI", "http://a/b?x=1&y=2")])
        XCTAssertTrue(xml.contains("x=1&amp;y=2"))
        XCTAssertTrue(xml.contains("<u:SetAVTransportURI"))
    }

    func testDescriptionParsing() {
        let xml = """
        <?xml version="1.0"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0"><device>
        <friendlyName>[TV] Living Room</friendlyName><manufacturer>Samsung Electronics</manufacturer><modelName>UE55</modelName>
        <UDN>uuid:1234</UDN><serviceList>
        <service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType><controlURL>/upnp/control/RenderingControl1</controlURL></service>
        <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/upnp/control/AVTransport1</controlURL></service>
        </serviceList></device></root>
        """
        let description = DLNADescription.parse(Data(xml.utf8), baseURL: URL(string: "http://192.168.1.5:9197/dmr")!)
        XCTAssertEqual(description?.friendlyName, "[TV] Living Room")
        XCTAssertEqual(description?.avTransportControlURL?.absoluteString, "http://192.168.1.5:9197/upnp/control/AVTransport1")
        XCTAssertEqual(description?.renderingControlURL?.absoluteString, "http://192.168.1.5:9197/upnp/control/RenderingControl1")
    }

    func testSSDPHeader() {
        let response = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nLOCATION: http://192.168.1.5:9197/dmr\r\n\r\n"
        XCTAssertEqual(SSDPDiscovery.header("location", in: response), "http://192.168.1.5:9197/dmr")
    }
}

final class NetworkTests: XCTestCase {
    func testSubnetHosts() {
        let ip: UInt32 = 0xC0A8_0117 // 192.168.1.23
        let hosts = NetworkInfo.hosts(ip: ip, netmask: 0xFFFF_FF00)
        XCTAssertEqual(hosts.count, 253)
        XCTAssertFalse(hosts.contains(ip))
        XCTAssertEqual(hosts.first, 0xC0A8_0101)
        XCTAssertEqual(hosts.last, 0xC0A8_01FE)
    }

    func testMimeTypes() {
        XCTAssertEqual(MediaServer.mimeType(forExtension: "JPG"), "image/jpeg")
        XCTAssertEqual(MediaServer.mimeType(forExtension: "mp4"), "video/mp4")
        XCTAssertEqual(MediaServer.mimeType(forExtension: "pdf"), "application/pdf")
    }

    func testTimeText() {
        XCTAssertEqual(65.0.timeText, "1:05")
        XCTAssertEqual(3723.0.timeText, "1:02:03")
    }
}

@MainActor
final class SettingsTests: XCTestCase {
    func testDefaultsAndReset() {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.hapticsEnabled)
        settings.accent = .pink
        XCTAssertEqual(AppSettings(defaults: defaults).accent, .pink)
        settings.resetAll()
        XCTAssertEqual(settings.accent, .blue)
    }
}

final class WebVideoQualityTests: XCTestCase {
    let master = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080
    hd/index.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720
    mid/index.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=854x480
    low/index.m3u8
    """

    func testAutomaticKeepsEverything() {
        XCTAssertEqual(WebVideoProxy.limitQuality(master, maxHeight: 0), master)
    }

    func testLimitsTo720() {
        let result = WebVideoProxy.limitQuality(master, maxHeight: 720)
        XCTAssertFalse(result.contains("hd/index.m3u8"))
        XCTAssertFalse(result.contains("1920x1080"))
        XCTAssertTrue(result.contains("mid/index.m3u8"))
        XCTAssertTrue(result.contains("low/index.m3u8"))
    }

    func testKeepsSmallestWhenNothingFits() {
        let result = WebVideoProxy.limitQuality(master, maxHeight: 360)
        XCTAssertEqual(result.components(separatedBy: "#EXT-X-STREAM-INF").count, 2)
        XCTAssertTrue(result.contains("low/index.m3u8"))
    }

    func testMediaPlaylistUnchanged() {
        let media = "#EXTM3U\n#EXTINF:4,\nseg1.ts\n#EXTINF:4,\nseg2.ts"
        XCTAssertEqual(WebVideoProxy.limitQuality(media, maxHeight: 480), media)
    }
}
