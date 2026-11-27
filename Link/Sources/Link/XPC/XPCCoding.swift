import Foundation

public enum XPCCodingError: Error, CustomStringConvertible, Equatable {
    case truncated(at: Int)
    case unsupportedType(UInt32, at: Int)
    case badMagic(UInt32)
    case badString(at: Int)
    case badLength(at: Int)

    public var description: String {
        switch self {
        case .truncated(let at): return "XPC data ends early at byte \(at)"
        case .unsupportedType(let code, let at): return String(format: "XPC type 0x%x at byte %d can't be decoded", code, at)
        case .badMagic(let magic): return String(format: "bad XPC magic 0x%08x", magic)
        case .badString(let at): return "XPC string at byte \(at) is not UTF-8 or has no terminator"
        case .badLength(let at): return "XPC length at byte \(at) runs past its container"
        }
    }
}

/// The XPC object serialization: little-endian, every value starting with a 32-bit type code,
/// strings and data padded to 4 bytes.
public enum XPCCoding {
    public static func encode(_ object: XPCObject) -> Data {
        var out = Data()
        encode(object, into: &out)
        return out
    }

    public static func encode(_ object: XPCObject, into out: inout Data) {
        func code(_ c: XPCObject.TypeCode) { out.appendLittleEndian(c.rawValue) }
        func pad() { while out.count % 4 != 0 { out.append(0) } }

        switch object {
        case .null:
            code(.null)
        case .bool(let b):
            code(.bool)
            out.appendLittleEndian(UInt32(b ? 1 : 0))
        case .int64(let i):
            code(.int64)
            out.appendLittleEndian(i)
        case .uint64(let u):
            code(.uint64)
            out.appendLittleEndian(u)
        case .double(let d):
            code(.double)
            out.appendLittleEndian(d.bitPattern)
        case .date(let ns):
            code(.date)
            out.appendLittleEndian(ns)
        case .data(let d):
            code(.data)
            out.appendLittleEndian(UInt32(d.count))
            out.append(d)
            pad()
        case .string(let s):
            code(.string)
            let utf8 = Data(s.utf8)
            out.appendLittleEndian(UInt32(utf8.count + 1))
            out.append(utf8)
            out.append(0)
            pad()
        case .uuid(let u):
            code(.uuid)
            withUnsafeBytes(of: u.uuid) { out.append(contentsOf: $0) }
        case .fd(let fd):
            code(.fd)
            out.appendLittleEndian(fd)
        case .shmem(let length):
            code(.shmem)
            out.appendLittleEndian(length)
            out.appendLittleEndian(UInt32(0))
        case .array(let items):
            code(.array)
            let lengthAt = out.count
            out.appendLittleEndian(UInt32(0))
            let bodyStart = out.count
            out.appendLittleEndian(UInt32(items.count))
            for item in items { encode(item, into: &out) }
            patchLength(&out, at: lengthAt, value: out.count - bodyStart)
        case .dictionary(let dictionary):
            encodeDictionary(dictionary, into: &out)
        case .fileTransfer(let id, let dictionary):
            code(.fileTransfer)
            out.appendLittleEndian(id)
            encodeDictionary(dictionary, into: &out)
        }
    }

    private static func encodeDictionary(_ dictionary: XPCDict, into out: inout Data) {
        out.appendLittleEndian(XPCObject.TypeCode.dictionary.rawValue)
        let lengthAt = out.count
        out.appendLittleEndian(UInt32(0))
        let bodyStart = out.count
        out.appendLittleEndian(UInt32(dictionary.count))
        for (key, value) in dictionary {
            out.append(Data(key.utf8))
            out.append(0)
            while out.count % 4 != 0 { out.append(0) }
            encode(value, into: &out)
        }
        patchLength(&out, at: lengthAt, value: out.count - bodyStart)
    }

    private static func patchLength(_ out: inout Data, at index: Int, value: Int) {
        let v = UInt32(value).littleEndian
        withUnsafeBytes(of: v) { bytes in
            for i in 0..<4 { out[out.startIndex + index + i] = bytes[i] }
        }
    }

    public static func decode(_ data: Data) throws -> XPCObject {
        var reader = XPCReader(bytes: [UInt8](data))
        return try reader.object()
    }
}

struct XPCReader {
    let bytes: [UInt8]
    var offset = 0
    var limit: Int

    init(bytes: [UInt8]) {
        self.bytes = bytes
        self.limit = bytes.count
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, offset + count <= limit else { throw XPCCodingError.truncated(at: offset) }
        defer { offset += count }
        return bytes[offset..<offset + count]
    }

    mutating func u16() throws -> UInt16 {
        let b = try take(2)
        return b.reversed().reduce(0) { $0 << 8 | UInt16($1) }
    }

    mutating func u32() throws -> UInt32 {
        let b = try take(4)
        return b.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func u64() throws -> UInt64 {
        let b = try take(8)
        return b.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func align4() throws {
        let rem = offset % 4
        if rem != 0 { _ = try take(4 - rem) }
    }

    mutating func object() throws -> XPCObject {
        let at = offset
        let raw = try u32()
        guard let code = XPCObject.TypeCode(rawValue: raw) else { throw XPCCodingError.unsupportedType(raw, at: at) }
        switch code {
        case .null:
            return .null
        case .bool:
            return .bool(try u32() & 0xff != 0)
        case .int64:
            return .int64(Int64(bitPattern: try u64()))
        case .uint64:
            return .uint64(try u64())
        case .double:
            return .double(Double(bitPattern: try u64()))
        case .date:
            return .date(Int64(bitPattern: try u64()))
        case .data:
            let length = Int(try u32())
            let d = Data(try take(length))
            try align4()
            return .data(d)
        case .string:
            let lengthAt = offset
            let length = Int(try u32())
            guard length >= 1 else { throw XPCCodingError.badString(at: lengthAt) }
            let raw = try take(length)
            let text = raw.prefix { $0 != 0 }
            guard let s = String(bytes: text, encoding: .utf8) else { throw XPCCodingError.badString(at: lengthAt) }
            try align4()
            return .string(s)
        case .uuid:
            let b = Array(try take(16))
            return .uuid(UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])))
        case .fd:
            return .fd(try u32())
        case .shmem:
            let length = try u32()
            _ = try u32()
            return .shmem(length)
        case .array:
            return try container(at: at) { reader, count in
                var items: [XPCObject] = []
                for _ in 0..<count { items.append(try reader.object()) }
                return .array(items)
            }
        case .dictionary:
            return .dictionary(try dictionaryBody(at: at))
        case .fileTransfer:
            let id = try u64()
            let inner = try object()
            guard case .dictionary(let d) = inner else { throw XPCCodingError.unsupportedType(raw, at: at) }
            return .fileTransfer(id: id, d)
        default:
            throw XPCCodingError.unsupportedType(raw, at: at)
        }
    }

    mutating func dictionaryBody(at: Int) throws -> XPCDict {
        let object = try container(at: at) { reader, count in
            var d = XPCDict()
            for _ in 0..<count {
                let keyStart = reader.offset
                guard let end = reader.bytes[keyStart..<reader.limit].firstIndex(of: 0) else {
                    throw XPCCodingError.badString(at: keyStart)
                }
                guard let key = String(bytes: reader.bytes[keyStart..<end], encoding: .utf8) else {
                    throw XPCCodingError.badString(at: keyStart)
                }
                reader.offset = end + 1
                try reader.align4()
                d[key] = try reader.object()
            }
            return .dictionary(d)
        }
        guard case .dictionary(let d) = object else { return XPCDict() }
        return d
    }

    /// Reads a length-prefixed container. The length covers the element count and the elements.
    mutating func container(at: Int, _ body: (inout XPCReader, Int) throws -> XPCObject) throws -> XPCObject {
        let lengthAt = offset
        let length = Int(try u32())
        let end = offset + length
        guard end <= limit else { throw XPCCodingError.badLength(at: lengthAt) }
        let outerLimit = limit
        limit = end
        let count = Int(try u32())
        let result = try body(&self, count)
        offset = end
        limit = outerLimit
        return result
    }
}
