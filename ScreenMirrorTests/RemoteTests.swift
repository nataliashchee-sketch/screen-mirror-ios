import AVFoundation
import XCTest
import Security
@testable import ScreenMirror

@MainActor
final class RemoteProtocolTests: XCTestCase {
    func testProtoWriterAndFields() {
        var writer = ProtoWriter()
        writer.varint(1, 2)
        writer.varint(2, 200)
        writer.message(10) { $0.string(1, "atvremote") }
        let fields = ProtoFields(writer.data)
        XCTAssertEqual(fields?.varints[1], 2)
        XCTAssertEqual(fields?.varints[2], 200)
        let inner = ProtoFields(fields!.blobs[10]!)
        XCTAssertEqual(inner?.blobs[1], Data("atvremote".utf8))
    }

    func testVarintFraming() {
        let a = Data(repeating: 1, count: 3)
        let b = Data(repeating: 2, count: 300)
        var buffer = VarintFraming.frame(a) + VarintFraming.frame(b) + Data([0x05, 0x01])
        let messages = VarintFraming.extract(from: &buffer)
        XCTAssertEqual(messages, [a, b])
        XCTAssertEqual(buffer, Data([0x05, 0x01]))
    }

    func testHexParsing() {
        XCTAssertEqual(Data(hexString: "A1B2C3"), Data([0xA1, 0xB2, 0xC3]))
        XCTAssertNil(Data(hexString: "ZZ"))
    }

    func testSelfSignedCertificateParses() throws {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048
        ]
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let certificate = try ClientCertificate.selfSignedCertificate(privateKey: privateKey)
        let key = try XCTUnwrap(SecCertificateCopyKey(certificate))
        let components = try ClientCertificate.rsaComponents(of: key)
        XCTAssertEqual(components.modulus.count, 256)
        XCTAssertEqual(components.exponent, Data([0x01, 0x00, 0x01]))
        let expected = try ClientCertificate.rsaComponents(of: XCTUnwrap(SecKeyCopyPublicKey(privateKey)))
        XCTAssertEqual(components.modulus, expected.modulus)
    }

    func testClientCertificateIsValid() throws {
        // Unsigned simulator builds (CI) have no keychain entitlement.
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "keychain-probe",
            kSecValueData as String: Data([1])
        ]
        SecItemDelete(probe as CFDictionary)
        let probeStatus = SecItemAdd(probe as CFDictionary, nil)
        SecItemDelete(probe as CFDictionary)
        if probeStatus == errSecMissingEntitlement {
            throw XCTSkip("Keychain is not available in an unsigned simulator build.")
        }
        let identity = try ClientCertificate.identity()
        var certificate: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identity, &certificate), errSecSuccess)
        XCTAssertNotNil(certificate)
        let components = try ClientCertificate.publicKeyComponents()
        XCTAssertEqual(components.modulus.count, 256)
        XCTAssertEqual(components.exponent, Data([0x01, 0x00, 0x01]))
        // Second call returns the stored identity.
        XCTAssertNoThrow(try ClientCertificate.identity())
    }

    func testOuterMessageHeader() {
        let data = AndroidTVRemote.outer { _ in }
        XCTAssertEqual([UInt8](data), [0x08, 0x02, 0x10, 0xC8, 0x01])
    }
}

@MainActor
final class FeatureLogicTests: XCTestCase {
    func testBrowserURLParsing() {
        XCTAssertEqual(BrowserModel.url(from: "example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(BrowserModel.url(from: "http://a.b/c")?.absoluteString, "http://a.b/c")
        XCTAssertEqual(BrowserModel.url(from: "funny cats")?.host(), "duckduckgo.com")
        XCTAssertNil(BrowserModel.url(from: "  "))
    }

    func testWeatherParsing() {
        let json = #"{"current":{"temperature_2m":21.6,"weather_code":2}}"#
        let weather = WeatherService.parse(Data(json.utf8))
        XCTAssertEqual(weather?.code, 2)
        XCTAssertEqual(weather?.text(celsius: true), "22°")
        XCTAssertEqual(weather?.text(celsius: false), "71°")
        XCTAssertEqual(weather?.symbol, "cloud.sun.fill")
    }

    func testPartyUploadHandling() {
        var received: (Data, String)?
        let request = HTTPServer.Request(method: "POST", path: "/party/upload", query: ["name": "Ann"], headers: [:], body: Data([1, 2, 3]))
        let response = PartySession.handle(request) { received = ($0, $1) }
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(received?.1, "Ann")
        let page = PartySession.handle(HTTPServer.Request(method: "GET", path: "/party", query: [:], headers: [:], body: Data())) { _, _ in }
        XCTAssertTrue(page.contentType.hasPrefix("text/html"))
    }

    func testChromecastMetadata() {
        var media = CastMedia(url: URL(string: "http://x/a.mp3")!, contentType: "audio/mpeg", title: "Song")
        media.artist = "Band"
        media.imageURL = URL(string: "http://x/c.jpg")
        let metadata = ChromecastPlayer.metadata(for: media)
        XCTAssertEqual(metadata["metadataType"] as? Int, 3)
        XCTAssertEqual(metadata["artist"] as? String, "Band")
    }

    func testDeepLinks() {
        XCTAssertEqual(DeepLink.mirror.url.absoluteString, "screenmirror://mirror")
        XCTAssertEqual(DeepLink(rawValue: "remote"), .remote)
    }

    func testPastedTextWithLink() {
        let url = BrowserModel.url(from: "Дивись серію https://example.org/series/1?ep=2 тут")
        XCTAssertEqual(url?.absoluteString, "https://example.org/series/1?ep=2")
    }

    func testAdsAreIgnoredAndLongVideoWins() {
        XCTAssertTrue(BrowserModel.isAd(URL(string: "https://pubads.g.doubleclick.net/x.mp4")!))
        XCTAssertFalse(BrowserModel.isAd(URL(string: "https://cdn.example.com/show/ep1.m3u8")!))
        let ad = BrowserModel.WebVideo(url: URL(string: "https://cdn.example.com/clip.mp4")!, duration: 20)
        let episode = BrowserModel.WebVideo(url: URL(string: "https://cdn.example.com/ep1.m3u8")!, duration: 2580)
        let ranked = BrowserModel.ranked([ad, episode])
        XCTAssertEqual(ranked.first, episode)
        let model = BrowserModel()
        model.videos = ranked
        XCTAssertEqual(model.mainVideo, episode)
    }

    func testProxyEncodingAndPlaylistRewrite() {
        let source = URL(string: "https://cdn.example.com/hls/master.m3u8?token=a+b")!
        let base = URL(string: "http://192.168.1.5:8898")!
        let token = WebVideoProxy.encode(source.absoluteString)
        XCTAssertFalse(token.contains("/"))
        XCTAssertEqual(WebVideoProxy.decode(token), source.absoluteString)
        let playlist = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n#EXTINF:4.0,\nseg1.ts\n"
        let rewritten = WebVideoProxy.rewritePlaylist(playlist, source: source, base: base)
        let lines = rewritten.components(separatedBy: "\n")
        XCTAssertTrue(lines[2] == "#EXTINF:4.0,")
        XCTAssertTrue(lines[3].hasPrefix("http://192.168.1.5:8898/proxy/"))
        XCTAssertTrue(lines[1].contains("URI=\"http://192.168.1.5:8898/proxy/"))
        let segmentToken = lines[3].components(separatedBy: "/")[4]
        XCTAssertEqual(WebVideoProxy.decode(segmentToken), "https://cdn.example.com/hls/seg1.ts")
    }

    func testSilentAudioBuffer() {
        let buffer = AudioTrackConverter.sampleBuffer(samples: [Int16](repeating: 0, count: 4410 * 2), at: CMTime(value: 1, timescale: 1))
        XCTAssertNotNil(buffer)
        XCTAssertEqual(buffer.map(CMSampleBufferGetNumSamples), 4410)
    }

    func testAudioConversionFromMono48k() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        input.frameLength = 4800
        let converter = AudioTrackConverter()
        let first = try XCTUnwrap(converter.convert(input))
        let second = try XCTUnwrap(converter.convert(input))
        // 2 × 0.1 s of stereo at 44.1 kHz. The resampler keeps a few hundred
        // frames inside and hands them out with the next buffer.
        XCTAssertEqual(Double(first.count + second.count) / 2, 8820, accuracy: 450)
        XCTAssertGreaterThan(second.count, first.count)
    }

    func testDiagnosticsReportHasHeader() {
        DiagnosticsLog.shared.add("test line")
        let report = DiagnosticsLog.shared.report()
        XCTAssertTrue(report.hasPrefix("Screen Mirror"))
        XCTAssertTrue(report.contains("test line"))
    }

    func testSilentWAVIsValid() {
        let data = BackgroundKeeper.silentWAV()
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(data.count, 44 + 16_000)
    }
}
