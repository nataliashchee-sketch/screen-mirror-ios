import Foundation

/// The CastMessage protobuf used by the Google Cast v2 protocol, encoded by hand
/// so the app does not need any third-party SDK.
public struct CastMessage: Equatable {
    public var sourceId: String
    public var destinationId: String
    public var namespace: String
    public var payload: String

    public init(sourceId: String, destinationId: String, namespace: String, payload: String) {
        self.sourceId = sourceId
        self.destinationId = destinationId
        self.namespace = namespace
        self.payload = payload
    }

    public init(sourceId: String = "sender-0", destinationId: String, namespace: String, json: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        self.init(sourceId: sourceId, destinationId: destinationId, namespace: namespace, payload: String(decoding: data, as: UTF8.self))
    }

    public var json: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    }

    // MARK: Protobuf

    public func encoded() -> Data {
        var out = Data()
        out.appendVarintField(1, 0) // protocol_version = CASTV2_1_0
        out.appendStringField(2, sourceId)
        out.appendStringField(3, destinationId)
        out.appendStringField(4, namespace)
        out.appendVarintField(5, 0) // payload_type = STRING
        out.appendStringField(6, payload)
        return out
    }

    /// Message with its 4-byte big-endian length prefix, ready for the socket.
    public func framed() -> Data {
        let body = encoded()
        var length = UInt32(body.count).bigEndian
        var out = Data(bytes: &length, count: 4)
        out.append(body)
        return out
    }

    public static func decode(_ data: Data) -> CastMessage? {
        var reader = ProtoReader(data: data)
        var message = CastMessage(sourceId: "", destinationId: "", namespace: "", payload: "")
        while let (field, wire) = reader.readTag() {
            switch wire {
            case 0:
                guard reader.readVarint() != nil else { return nil }
            case 2:
                guard let bytes = reader.readBytes() else { return nil }
                let text = String(decoding: bytes, as: UTF8.self)
                switch field {
                case 2: message.sourceId = text
                case 3: message.destinationId = text
                case 4: message.namespace = text
                case 6: message.payload = text
                default: break
                }
            case 5:
                guard reader.skip(4) else { return nil }
            case 1:
                guard reader.skip(8) else { return nil }
            default:
                return nil
            }
        }
        return message
    }
}

public enum CastNamespace {
    public static let connection = "urn:x-cast:com.google.cast.tp.connection"
    public static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    public static let receiver = "urn:x-cast:com.google.cast.receiver"
    public static let media = "urn:x-cast:com.google.cast.media"
}

private struct ProtoReader {
    let data: Data
    var index: Int

    init(data: Data) {
        self.data = data
        self.index = data.startIndex
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < data.endIndex {
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }

    mutating func readTag() -> (Int, Int)? {
        guard index < data.endIndex, let tag = readVarint() else { return nil }
        return (Int(tag >> 3), Int(tag & 7))
    }

    mutating func readBytes() -> Data? {
        guard let length = readVarint(), index + Int(length) <= data.endIndex else { return nil }
        let bytes = data[index..<(index + Int(length))]
        index += Int(length)
        return Data(bytes)
    }

    mutating func skip(_ count: Int) -> Bool {
        guard index + count <= data.endIndex else { return false }
        index += count
        return true
    }
}

extension Data {
    mutating func appendVarint(_ value: UInt64) {
        var value = value
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            append(byte)
        } while value != 0
    }

    mutating func appendVarintField(_ field: Int, _ value: UInt64) {
        appendVarint(UInt64(field << 3 | 0))
        appendVarint(value)
    }

    mutating func appendStringField(_ field: Int, _ value: String) {
        let bytes = Data(value.utf8)
        appendVarint(UInt64(field << 3 | 2))
        appendVarint(UInt64(bytes.count))
        append(bytes)
    }
}
