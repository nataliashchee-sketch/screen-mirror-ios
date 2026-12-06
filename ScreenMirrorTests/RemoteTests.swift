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
}
