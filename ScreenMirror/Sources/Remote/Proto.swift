import Foundation

/// Minimal protobuf writer/reader for the Android TV Remote protocol.
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ field: Int, _ value: Int) {
        data.appendVarint(UInt64(field << 3 | 0))
        data.appendVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        data.appendVarint(UInt64(field << 3 | 2))
        data.appendVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }

    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var inner = ProtoWriter()
        build(&inner)
        bytes(field, inner.data)
    }
}

/// Decoded protobuf fields: varints and length-delimited values by field number.
struct ProtoFields {
    var varints: [Int: Int] = [:]
    var blobs: [Int: Data] = [:]

    init?(_ data: Data) {
        var index = data.startIndex
        func readVarint() -> UInt64? {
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
        while index < data.endIndex {
            guard let tag = readVarint() else { return nil }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let value = readVarint() else { return nil }
                varints[field] = Int(truncatingIfNeeded: value)
            case 2:
                guard let length = readVarint(), index + Int(length) <= data.endIndex else { return nil }
                blobs[field] = Data(data[index..<(index + Int(length))])
                index += Int(length)
            case 5:
                index += 4
            case 1:
                index += 8
            default:
                return nil
            }
        }
    }
}

/// Splits varint-length-prefixed messages out of a buffer.
enum VarintFraming {
    static func frame(_ message: Data) -> Data {
        var out = Data()
        out.appendVarint(UInt64(message.count))
        out.append(message)
        return out
    }

    static func extract(from buffer: inout Data) -> [Data] {
        var messages: [Data] = []
        while true {
            var index = buffer.startIndex
            var length: UInt64 = 0
            var shift: UInt64 = 0
            var complete = false
            while index < buffer.endIndex {
                let byte = buffer[index]
                index += 1
                length |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { complete = true; break }
                shift += 7
            }
            guard complete, buffer.distance(from: index, to: buffer.endIndex) >= Int(length) else { break }
            messages.append(Data(buffer[index..<(index + Int(length))]))
            buffer = Data(buffer[(index + Int(length))...])
        }
        return messages
    }
}
