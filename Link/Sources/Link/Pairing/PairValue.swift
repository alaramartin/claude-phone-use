import Foundation

/// A value in a remote pairing message. The JSON channel carries `data` as base64 strings;
/// the XPC channel carries it as raw data.
public indirect enum PairValue: Equatable, CustomStringConvertible {
    case dict([String: PairValue])
    case array([PairValue])
    case string(String)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case bool(Bool)
    case data(Data)
    case null

    public subscript(key: String) -> PairValue? {
        if case .dict(let entries) = self { return entries[key] }
        return nil
    }

    /// Follows a path of dictionary keys.
    public func at(_ path: String...) -> PairValue? {
        var current: PairValue? = self
        for key in path { current = current?[key] }
        return current
    }

    public var dictionary: [String: PairValue]? {
        if case .dict(let entries) = self { return entries }
        return nil
    }

    public var string: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    public var integer: Int64? {
        switch self {
        case .int(let value): return value
        case .uint(let value): return value <= UInt64(Int64.max) ? Int64(value) : nil
        case .double(let value): return value == value.rounded() ? Int64(exactly: value) : nil
        default: return nil
        }
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// Raw bytes, decoding a base64 string when the value came over the JSON channel.
    public var bytes: Data? {
        switch self {
        case .data(let data): return data
        case .string(let text): return Data(base64Encoded: text)
        default: return nil
        }
    }

    public var description: String { jsonString(pretty: false) }

    // MARK: JSON

    public func jsonObject() -> Any {
        switch self {
        case .dict(let entries): return entries.mapValues { $0.jsonObject() }
        case .array(let items): return items.map { $0.jsonObject() }
        case .string(let text): return text
        case .int(let value): return NSNumber(value: value)
        case .uint(let value): return NSNumber(value: value)
        case .double(let value): return NSNumber(value: value)
        case .bool(let value): return NSNumber(value: value)
        case .data(let data): return data.base64EncodedString()
        case .null: return NSNull()
        }
    }

    public func jsonData() throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject(), options: [.sortedKeys, .withoutEscapingSlashes])
    }

    public func jsonString(pretty: Bool) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        if pretty { options.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: jsonObject(), options: options) else {
            return "<unprintable>"
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func fromJSON(_ data: Data) throws -> PairValue {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return from(jsonObject: object)
    }

    public static func from(jsonObject object: Any) -> PairValue {
        switch object {
        case let entries as [String: Any]:
            return .dict(entries.mapValues { from(jsonObject: $0) })
        case let items as [Any]:
            return .array(items.map { from(jsonObject: $0) })
        case let text as String:
            return .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number) {
                let value = number.doubleValue
                if value == value.rounded(), let exact = Int64(exactly: value) { return .int(exact) }
                return .double(value)
            }
            if number.int64Value < 0 { return .int(number.int64Value) }
            if number.uint64Value > UInt64(Int64.max) { return .uint(number.uint64Value) }
            return .int(number.int64Value)
        case is NSNull:
            return .null
        case let data as Data:
            return .data(data)
        default:
            return .string("\(object)")
        }
    }
}

extension PairValue: ExpressibleByDictionaryLiteral, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral
{
    public init(dictionaryLiteral elements: (String, PairValue)...) {
        self = .dict(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }

    public init(stringLiteral value: String) {
        self = .string(value)
    }

    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }

    public init(integerLiteral value: Int64) {
        self = .int(value)
    }

    public init(arrayLiteral elements: PairValue...) {
        self = .array(elements)
    }
}
