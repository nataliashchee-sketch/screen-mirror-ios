import AVFoundation
import CoreImage
import UIKit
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
        XCTAssertEqual(DeepLink.remote.url.absoluteString, "screenmirror://remote")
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

@MainActor
final class NewFeatureTests: XCTestCase {
    func testBrowserBookmarksAndHistory() {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let library = BrowserLibrary(defaults: defaults)
        let url = URL(string: "https://example.com/page#top")!
        library.toggleBookmark(url: url, title: "Example")
        XCTAssertTrue(library.isBookmarked(URL(string: "https://example.com/page")!))
        library.addToHistory(url: url, title: "Example")
        library.addToHistory(url: URL(string: "https://example.com/page/")!, title: "Example 2")
        XCTAssertEqual(library.history.count, 1)
        XCTAssertEqual(library.bookmarks.first?.title, "Example 2")
        // Saved between launches.
        let reloaded = BrowserLibrary(defaults: defaults)
        XCTAssertEqual(reloaded.bookmarks.count, 1)
        XCTAssertEqual(reloaded.history.count, 1)
        library.toggleBookmark(url: url, title: "")
        XCTAssertFalse(library.isBookmarked(url))
        for i in 0..<80 { library.addToHistory(url: URL(string: "https://site\(i).com")!, title: "") }
        XCTAssertEqual(library.history.count, BrowserLibrary.historyLimit)
        library.clearHistory()
        XCTAssertTrue(library.history.isEmpty)
    }

    func testRadioDecoding() throws {
        let json = """
        [{"stationuuid":"a","name":"Radio One","url_resolved":"https://s.example/live.mp3","favicon":"","codec":"MP3","bitrate":128,"country":"Ukraine","tags":""},
         {"stationuuid":"b","name":"Copy","url_resolved":"https://s.example/live.mp3","favicon":null,"codec":"MP3","bitrate":128,"country":"Ukraine","tags":""},
         {"stationuuid":"c","name":"AAC","url_resolved":"https://s.example/aac","favicon":"https://s.example/i.png","codec":"AAC+","bitrate":64,"country":"","tags":""}]
        """
        let stations = try RadioService.decode(Data(json.utf8))
        XCTAssertEqual(stations.map(\.id), ["a", "c"])
        XCTAssertEqual(stations[0].contentType, "audio/mpeg")
        XCTAssertEqual(stations[1].contentType, "audio/aac")
        XCTAssertNil(stations[0].iconURL)
        XCTAssertEqual(stations[0].subtitle, "Ukraine · MP3 · 128 kbps")
        let url = RadioService.url(server: "de1.api.radio-browser.info", path: "/json/stations/search",
                                   query: [URLQueryItem(name: "name", value: "Хіт FM")])
        XCTAssertTrue(url?.absoluteString.hasPrefix("https://de1.api.radio-browser.info/json/stations/search?name=") ?? false)
    }

    func testTVAppsAndKeys() {
        XCTAssertEqual(Set(TVApp.all.map(\.id)).count, TVApp.all.count)
        XCTAssertTrue(TVApp.all.allSatisfy { $0.link.hasPrefix("https://") || $0.link.hasPrefix("market://launch?id=") })
        XCTAssertEqual(TVApp.music.map(\.id), ["spotify", "ytmusic"])
        XCTAssertEqual(AndroidTVRemote.Key.digit(0).rawValue, 7)
        XCTAssertEqual(AndroidTVRemote.Key.digit(9).rawValue, 16)
        XCTAssertEqual(RemoteCommandHandler.key(for: .volumeUp), .volumeUp)
        XCTAssertEqual(RemoteCommandHandler.key(for: .playPause), .playPause)
    }

    func testMagnifierArea() {
        let full = PresenterView.visibleRect(zoom: 1, origin: .zero)
        XCTAssertEqual(full, CGRect(x: 0, y: 0, width: 1, height: 1))
        let zoomed = PresenterView.visibleRect(zoom: 2, origin: CGPoint(x: 0.9, y: -1))
        XCTAssertEqual(zoomed.width, 0.5, accuracy: 0.0001)
        XCTAssertEqual(zoomed.minX, 0.5, accuracy: 0.0001)
        XCTAssertEqual(zoomed.minY, 0, accuracy: 0.0001)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let part = PresenterView.crop(image, to: zoomed)
        XCTAssertEqual(part.size.width, 1920, accuracy: 1)
        XCTAssertEqual(part.size.height, 1440, accuracy: 2)
    }

    func testSlideshowFrames() throws {
        let canvas = CGRect(x: 0, y: 0, width: 320, height: 180)
        let card = { (index: Int) -> CIImage in
            CIImage(color: index == 0 ? .red : .blue).cropped(to: canvas)
        }
        for style in SlideTransition.allCases {
            for time in [0.0, 2.5, 4.5, 5.2, 9.9] {
                let frame = SlideshowRenderer.composeFrame(time: time, count: 2, perPhoto: 5, transition: style, canvas: canvas, card: card)
                XCTAssertEqual(frame.extent, canvas)
            }
        }
    }

    func testSlideshowVideo() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).jpg")
        try XCTUnwrap(image.jpegData(compressionQuality: 0.8)).write(to: file)
        var options = SlideshowRenderer.Options(secondsPerPhoto: 2, transition: .zoom)
        options.size = CGSize(width: 320, height: 180)
        options.fps = 10
        let video = try await SlideshowRenderer.render(photos: [file, file], music: nil, options: options) { _ in }
        let duration = try await AVURLAsset(url: video).load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(duration), 4, accuracy: 0.3)
    }
}

final class PlaybackEndTests: XCTestCase {
    func testHasEnded() {
        var s = PlaybackStatus()
        XCTAssertFalse(s.hasEnded)
        s.idleReason = "FINISHED"
        XCTAssertTrue(s.hasEnded)
        s.idleReason = PlaybackStatus.playerClosed
        XCTAssertTrue(s.hasEnded)
        s.state = .playing
        XCTAssertFalse(s.hasEnded)
    }
}
