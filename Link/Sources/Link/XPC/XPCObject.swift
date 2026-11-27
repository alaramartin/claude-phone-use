import Foundation

/// A value in the XPC serialization RemoteXPC carries.
public indirect enum XPCObject: Equatable {
    case null
    case bool(Bool)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    /// Nanoseconds since 1970-01-01 00:00:00 UTC.
    case date(Int64)
    case data(Data)
    case string(String)
    case uuid(UUID)
    case fd(UInt32)
    /// A shared-memory region, carried as its length.
    case shmem(UInt32)
    case array([XPCObject])
    case dictionary(XPCDict)
    /// A file sent on its own HTTP/2 stream; the dictionary holds the size under "s".
    case fileTransfer(id: UInt64, XPCDict)

    public enum TypeCode: UInt32 {
        case null = 0x1000
        case bool = 0x2000
        case int64 = 0x3000
        case uint64 = 0x4000
        case double = 0x5000
        case pointer = 0x6000
        case date = 0x7000
        case data = 0x8000
        case string = 0x9000
        case uuid = 0xa000
        case fd = 0xb000
        case shmem = 0xc000
        case machSend = 0xd000
        case array = 0xe000
        case dictionary = 0xf000
        case error = 0x10000
        case connection = 0x11000
        case endpoint = 0x12000
        case serializer = 0x13000
        case pipe = 0x14000
        case machReceive = 0x15000
        case bundle = 0x16000
        case service = 0x17000
        case serviceInstance = 0x18000
        case activity = 0x19000
        case fileTransfer = 0x1a000
    }

    public static func date(_ date: Date) -> XPCObject {
        .date(Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded()))
    }

    // MARK: Reading values

    public subscript(key: String) -> XPCObject? {
        if case .dictionary(let d) = self { return d[key] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var data: Data? { if case .data(let d) = self { return d }; return nil }
    public var uuid: UUID? { if case .uuid(let u) = self { return u }; return nil }
    public var array: [XPCObject]? { if case .array(let a) = self { return a }; return nil }
    public var dictionary: XPCDict? { if case .dictionary(let d) = self { return d }; return nil }
    public var double: Double? {
        switch self {
        case .double(let d): return d
        case .int64(let i): return Double(i)
        case .uint64(let u): return Double(u)
        default: return nil
        }
    }

    /// The value as a signed integer, from an int64, a uint64 that fits, or a decimal string.
    public var int: Int? {
        switch self {
        case .int64(let i): return Int(i)
        case .uint64(let u): return u <= UInt64(Int.max) ? Int(u) : nil
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    public var dateValue: Date? {
        if case .date(let ns) = self { return Date(timeIntervalSince1970: Double(ns) / 1_000_000_000) }
        return nil
    }
}

/// An XPC dictionary. Keys keep their insertion order, which the wire format preserves.
public struct XPCDict: Equatable, ExpressibleByDictionaryLiteral, Sequence {
    public private(set) var entries: [(key: String, value: XPCObject)] = []

    public init() {}

    public init(_ entries: [(String, XPCObject)]) {
        for (key, value) in entries { self[key] = value }
    }

    public init(dictionaryLiteral elements: (String, XPCObject)...) {
        self.init(elements)
    }

    public var keys: [String] { entries.map(\.key) }
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    public subscript(key: String) -> XPCObject? {
        get { entries.first { $0.key == key }?.value }
        set {
            if let index = entries.firstIndex(where: { $0.key == key }) {
                if let newValue { entries[index].value = newValue } else { entries.remove(at: index) }
            } else if let newValue {
                entries.append((key, newValue))
            }
        }
    }

    public func makeIterator() -> IndexingIterator<[(key: String, value: XPCObject)]> {
        entries.makeIterator()
    }

    public static func == (a: XPCDict, b: XPCDict) -> Bool {
        a.entries.count == b.entries.count && zip(a.entries, b.entries).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
}

extension XPCObject: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: XPCObject...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, XPCObject)...) { self = .dictionary(XPCDict(elements)) }
}
