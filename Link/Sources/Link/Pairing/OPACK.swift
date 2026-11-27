import Foundation

/// Apple's compact binary object format, used for the device information inside pair-setup.
public enum OPACK {
    public enum DecodeError: Error, Equatable {
        case truncated
        case unknownTag(UInt8)
        case badReference(Int)
        case badString
    }

    public static func encode(_ value: PairValue) -> Data {
        var out = Data()
        write(value, into: &out)
        return out
    }

    private static func write(_ value: PairValue, into out: inout Data) {
        switch value {
        case .bool(let flag):
            out.append(flag ? 0x01 : 0x02)
        case .null:
            out.append(0x04)
        case .int(let number):
            writeInteger(number, into: &out)
        case .uint(let number):
            if number <= UInt64(Int64.max) {
                writeInteger(Int64(number), into: &out)
            } else {
                out.append(0x33)
                appendLittleEndian(number, bytes: 8, into: &out)
            }
        case .double(let number):
            out.append(0x36)
            appendLittleEndian(number.bitPattern, bytes: 8, into: &out)
        case .string(let text):
            writeSized(Data(text.utf8), inlineBase: 0x40, sizedBase: 0x61, into: &out)
        case .data(let bytes):
            writeSized(bytes, inlineBase: 0x70, sizedBase: 0x91, into: &out)
        case .array(let items):
            if items.count < 15 {
                out.append(0xD0 + UInt8(items.count))
                for item in items { write(item, into: &out) }
            } else {
                out.append(0xDF)
                for item in items { write(item, into: &out) }
                out.append(0x03)
            }
        case .dict(let entries):
            let sorted = entries.sorted { $0.key < $1.key }
            if sorted.count < 15 {
                out.append(0xE0 + UInt8(sorted.count))
            } else {
                out.append(0xEF)
            }
            for (key, item) in sorted {
                write(.string(key), into: &out)
                write(item, into: &out)
            }
            if sorted.count >= 15 { out.append(0x03) }
        }
    }

    private static func writeInteger(_ number: Int64, into out: inout Data) {
        if number >= 0 && number <= 0x27 {
            out.append(0x08 + UInt8(number))
        } else if number >= Int64(Int8.min) && number <= Int64(Int8.max) {
            out.append(0x30)
            appendLittleEndian(UInt64(bitPattern: number), bytes: 1, into: &out)
        } else if number >= Int64(Int16.min) && number <= Int64(Int16.max) {
            out.append(0x31)
            appendLittleEndian(UInt64(bitPattern: number), bytes: 2, into: &out)
        } else if number >= Int64(Int32.min) && number <= Int64(Int32.max) {
            out.append(0x32)
            appendLittleEndian(UInt64(bitPattern: number), bytes: 4, into: &out)
        } else {
            out.append(0x33)
            appendLittleEndian(UInt64(bitPattern: number), bytes: 8, into: &out)
        }
    }

    private static func writeSized(_ bytes: Data, inlineBase: UInt8, sizedBase: UInt8, into out: inout Data) {
        let count = bytes.count
        if count <= 0x20 {
            out.append(inlineBase + UInt8(count))
        } else if count <= 0xFF {
            out.append(sizedBase)
            appendLittleEndian(UInt64(count), bytes: 1, into: &out)
        } else if count <= 0xFFFF {
            out.append(sizedBase + 1)
            appendLittleEndian(UInt64(count), bytes: 2, into: &out)
        } else if count <= 0xFF_FFFF {
            out.append(sizedBase + 2)
            appendLittleEndian(UInt64(count), bytes: 3, into: &out)
        } else {
            out.append(sizedBase + 3)
            appendLittleEndian(UInt64(count), bytes: 4, into: &out)
        }
        out.append(bytes)
    }

    private static func appendLittleEndian(_ value: UInt64, bytes: Int, into out: inout Data) {
        for index in 0..<bytes { out.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))) }
    }

    public static func decode(_ data: Data) throws -> PairValue {
        var reader = Reader(bytes: [UInt8](data))
        return try reader.value()
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var objects: [PairValue] = []

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw DecodeError.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func take(_ count: Int) throws -> [UInt8] {
            guard count >= 0, offset + count <= bytes.count else { throw DecodeError.truncated }
            defer { offset += count }
            return Array(bytes[offset..<(offset + count)])
        }

        mutating func littleEndian(_ count: Int) throws -> UInt64 {
            let raw = try take(count)
            var value: UInt64 = 0
            for (index, byte) in raw.enumerated() { value |= UInt64(byte) << (8 * UInt64(index)) }
            return value
        }

        mutating func remember(_ value: PairValue) -> PairValue {
            objects.append(value)
            return value
        }

        mutating func value() throws -> PairValue {
            let tag = try byte()
            switch tag {
            case 0x01: return .bool(true)
            case 0x02: return .bool(false)
            case 0x04: return .null
            case 0x05: return remember(.data(Data(try take(16))))
            case 0x06: return remember(.double(Double(bitPattern: try littleEndian(8))))
            case 0x08...0x2F: return .int(Int64(tag) - 8)
            case 0x30: return remember(.int(Int64(Int8(bitPattern: UInt8(try littleEndian(1))))))
            case 0x31: return remember(.int(Int64(Int16(bitPattern: UInt16(try littleEndian(2))))))
            case 0x32: return remember(.int(Int64(Int32(bitPattern: UInt32(try littleEndian(4))))))
            case 0x33: return remember(.int(Int64(bitPattern: try littleEndian(8))))
            case 0x35: return remember(.double(Double(Float(bitPattern: UInt32(try littleEndian(4))))))
            case 0x36: return remember(.double(Double(bitPattern: try littleEndian(8))))
            case 0x40...0x60, 0x61...0x64:
                let count = tag <= 0x60 ? Int(tag - 0x40) : Int(try littleEndian(Int(tag - 0x60)))
                guard let text = String(bytes: try take(count), encoding: .utf8) else { throw DecodeError.badString }
                return remember(.string(text))
            case 0x70...0x90, 0x91...0x94:
                let count = tag <= 0x90 ? Int(tag - 0x70) : Int(try littleEndian(Int(tag - 0x90)))
                return remember(.data(Data(try take(count))))
            case 0xA0...0xC0:
                return try reference(Int(tag - 0xA0))
            case 0xC1...0xC4:
                return try reference(Int(try littleEndian(Int(tag - 0xC0))))
            case 0xD0...0xDF:
                var items: [PairValue] = []
                if tag == 0xDF {
                    while try peekIsTerminator() == false { items.append(try value()) }
                    offset += 1
                } else {
                    for _ in 0..<Int(tag - 0xD0) { items.append(try value()) }
                }
                return .array(items)
            case 0xE0...0xEF:
                var entries: [String: PairValue] = [:]
                func entry(_ reader: inout Reader) throws {
                    let key = try reader.value()
                    let item = try reader.value()
                    entries[key.string ?? key.description] = item
                }
                if tag == 0xEF {
                    while try peekIsTerminator() == false { try entry(&self) }
                    offset += 1
                } else {
                    for _ in 0..<Int(tag - 0xE0) { try entry(&self) }
                }
                return .dict(entries)
            default:
                throw DecodeError.unknownTag(tag)
            }
        }

        func peekIsTerminator() throws -> Bool {
            guard offset < bytes.count else { throw DecodeError.truncated }
            return bytes[offset] == 0x03
        }

        func reference(_ index: Int) throws -> PairValue {
            guard index < objects.count else { throw DecodeError.badReference(index) }
            return objects[index]
        }
    }
}
