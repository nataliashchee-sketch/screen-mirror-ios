import CryptoKit
import Foundation
import Security

/// Creates and stores the self-signed client certificate the Android TV
/// remote protocol needs. Built by hand because iOS has no API for it.
enum ClientCertificate {
    static let label = "com.brightcast.screenmirror.atvremote"
    private static let tag = Data("com.brightcast.screenmirror.atvremote.key".utf8)

    /// The identity (certificate + private key) used for TLS, created on first use.
    static func identity() throws -> SecIdentity {
        if let existing = findIdentity() { return existing }
        try create()
        guard let identity = findIdentity() else { throw RemoteError.certificate }
        return identity
    }

    /// RSA modulus and exponent of our public key, for the pairing secret.
    static func publicKeyComponents() throws -> (modulus: Data, exponent: Data) {
        let identity = try identity()
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        guard let certificate, let key = SecCertificateCopyKey(certificate) else { throw RemoteError.certificate }
        return try rsaComponents(of: key)
    }

    static func rsaComponents(of key: SecKey) throws -> (modulus: Data, exponent: Data) {
        guard let der = SecKeyCopyExternalRepresentation(key, nil) as Data? else { throw RemoteError.certificate }
        // RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }
        var reader = DERReader(der)
        guard reader.enter(tag: 0x30), let modulus = reader.read(tag: 0x02), let exponent = reader.read(tag: 0x02) else {
            throw RemoteError.certificate
        }
        return (modulus.drop(while: { $0 == 0 }).asData, exponent.drop(while: { $0 == 0 }).asData)
    }

    private static func findIdentity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let result else { return nil }
        return (result as! SecIdentity)
    }

    private static func create() throws {
        // Remove leftovers from an earlier attempt.
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label] as CFDictionary)

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrLabel as String: label,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else { throw RemoteError.certificate }
        let certificate = try selfSignedCertificate(privateKey: privateKey)
        let status = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw RemoteError.certificate }
    }

    /// Builds and signs the X.509 certificate for a private key (no keychain needed).
    static func selfSignedCertificate(privateKey: SecKey) throws -> SecCertificate {
        var error: Unmanaged<CFError>?
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let publicDER = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else { throw RemoteError.certificate }
        let tbs = tbsCertificate(publicKeyPKCS1: publicDER)
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &error) as Data? else {
            throw RemoteError.certificate
        }
        let certificateDER = DER.sequence([tbs, sha256WithRSA, DER.bitString(signature)])
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else { throw RemoteError.certificate }
        return certificate
    }

    static let sha256WithRSA = DER.sequence([DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]), DER.null])
    static let rsaEncryption = DER.sequence([DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]), DER.null])

    static func tbsCertificate(publicKeyPKCS1: Data) -> Data {
        let name = DER.sequence([DER.set([DER.sequence([DER.oid([0x55, 0x04, 0x03]), DER.utf8String("atvremote")])])])
        let now = Date()
        let validity = DER.sequence([DER.utcTime(now.addingTimeInterval(-86_400)), DER.utcTime(now.addingTimeInterval(86_400 * 365 * 20))])
        var serial = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
        serial[0] &= 0x7F
        let spki = DER.sequence([rsaEncryption, DER.bitString(publicKeyPKCS1)])
        return DER.sequence([
            DER.tagged(0xA0, DER.integer(Data([2]))),
            DER.integer(serial),
            sha256WithRSA,
            name,
            validity,
            name,
            spki
        ])
    }
}

/// Tiny DER encoder.
enum DER {
    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 { bytes.insert(UInt8(value & 0xFF), at: 0); value >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func tagged(_ tag: UInt8, _ content: Data) -> Data { Data([tag]) + length(content.count) + content }
    static func sequence(_ items: [Data]) -> Data { tagged(0x30, items.reduce(Data(), +)) }
    static func set(_ items: [Data]) -> Data { tagged(0x31, items.reduce(Data(), +)) }
    static func integer(_ value: Data) -> Data { tagged(0x02, (value.first ?? 0) >= 0x80 ? Data([0]) + value : value) }
    static func oid(_ bytes: [UInt8]) -> Data { tagged(0x06, Data(bytes)) }
    static let null = Data([0x05, 0x00])
    static func bitString(_ value: Data) -> Data { tagged(0x03, Data([0]) + value) }
    static func utf8String(_ value: String) -> Data { tagged(0x0C, Data(value.utf8)) }
    static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tagged(0x17, Data(formatter.string(from: date).utf8))
    }
}

/// Tiny DER reader for RSA public keys.
struct DERReader {
    private let data: Data
    private var index: Int

    init(_ data: Data) {
        self.data = data
        self.index = data.startIndex
    }

    private mutating func readLength() -> Int? {
        guard index < data.endIndex else { return nil }
        let first = data[index]
        index += 1
        if first < 0x80 { return Int(first) }
        let count = Int(first & 0x7F)
        guard count <= 4, index + count <= data.endIndex else { return nil }
        var value = 0
        for _ in 0..<count { value = (value << 8) | Int(data[index]); index += 1 }
        return value
    }

    /// Steps inside a constructed element (for example a SEQUENCE).
    mutating func enter(tag: UInt8) -> Bool {
        guard index < data.endIndex, data[index] == tag else { return false }
        index += 1
        return readLength() != nil
    }

    mutating func read(tag: UInt8) -> Data? {
        guard index < data.endIndex, data[index] == tag else { return nil }
        index += 1
        guard let length = readLength(), index + length <= data.endIndex else { return nil }
        defer { index += length }
        return Data(data[index..<(index + length)])
    }
}

extension Data.SubSequence {
    var asData: Data { Data(self) }
}

enum RemoteError: LocalizedError {
    case certificate
    case connection(String)
    case wrongCode
    case notPaired

    var errorDescription: String? {
        switch self {
        case .certificate: return String(localized: "Could not create the security key for the remote.")
        case .connection(let reason): return String(localized: "Could not reach the TV (\(reason)).")
        case .wrongCode: return String(localized: "The code is not correct. Check the TV screen and try again.")
        case .notPaired: return String(localized: "Pair the remote with your TV first.")
        }
    }
}
