import Foundation

/// The type-length-value format of the pairing messages (HomeKit TLV8). Values longer than 255 bytes
/// are split into consecutive items of the same type, and the decoder joins them again.
public struct TLV8: Equatable {
    public enum Kind: UInt8 {
        case method = 0x00
        case identifier = 0x01
        case salt = 0x02
        case publicKey = 0x03
        case proof = 0x04
        case encryptedData = 0x05
        case state = 0x06
        case error = 0x07
        case retryDelay = 0x08
        case certificate = 0x09
        case signature = 0x0a
        case permissions = 0x0b
        case fragmentData = 0x0c
        case fragmentLast = 0x0d
        case sessionID = 0x0e
        case ttl = 0x0f
        case extraData = 0x10
        case info = 0x11
        case acl = 0x12
        case flags = 0x13
        case validationData = 0x14
        case separator = 0xff
    }

    public struct Item: Equatable {
        public var type: UInt8
        public var value: Data

        public init(_ kind: Kind, _ value: Data) {
            self.type = kind.rawValue
            self.value = value
        }

        public init(type: UInt8, value: Data) {
            self.type = type
            self.value = value
        }
    }

    public var items: [Item]

    public init(_ items: [Item] = []) {
        self.items = items
    }

    public init(_ pairs: [(Kind, Data)]) {
        self.items = pairs.map { Item($0.0, $0.1) }
    }

    public subscript(kind: Kind) -> Data? {
        items.first { $0.type == kind.rawValue }?.value
    }

    public func encoded() -> Data {
        var out = Data()
        for (index, item) in items.enumerated() {
            if index > 0, items[index - 1].type == item.type {
                out.append(Kind.separator.rawValue)
                out.append(0)
            }
            if item.value.isEmpty {
                out.append(item.type)
                out.append(0)
                continue
            }
            var offset = 0
            while offset < item.value.count {
                let length = min(255, item.value.count - offset)
                out.append(item.type)
                out.append(UInt8(length))
                out.append(item.value.subdata(in: (item.value.startIndex + offset)..<(item.value.startIndex + offset + length)))
                offset += length
            }
        }
        return out
    }

    public enum DecodeError: Error, Equatable {
        case truncated(at: Int)
    }

    public static func decode(_ data: Data) throws -> TLV8 {
        let bytes = [UInt8](data)
        var items: [Item] = []
        var index = 0
        var continuing = false
        while index < bytes.count {
            guard index + 2 <= bytes.count else { throw DecodeError.truncated(at: index) }
            let type = bytes[index]
            let length = Int(bytes[index + 1])
            guard index + 2 + length <= bytes.count else { throw DecodeError.truncated(at: index) }
            let value = Data(bytes[(index + 2)..<(index + 2 + length)])
            index += 2 + length
            if type == Kind.separator.rawValue {
                continuing = false
                continue
            }
            if continuing, let last = items.last, last.type == type {
                items[items.count - 1].value.append(value)
            } else {
                items.append(Item(type: type, value: value))
            }
            continuing = true
        }
        return TLV8(items)
    }
}

extension TLV8: CustomStringConvertible {
    public var description: String {
        items.map { item in
            let name = Kind(rawValue: item.type).map { "\($0)" } ?? String(format: "0x%02x", item.type)
            let shown = item.value.count <= 16 ? item.value.hex : item.value.prefix(16).hex + "..."
            return "\(name)[\(item.value.count)]=\(shown)"
        }.joined(separator: " ")
    }
}

extension Data {
    public var hex: String {
        map { String(format: "%02x", $0) }.joined()
    }

    public init?(hex: String) {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0 else { return nil }
        var out = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        self = out
    }
}
