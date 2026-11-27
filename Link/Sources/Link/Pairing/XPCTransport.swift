import Foundation

/// Carries remote pairing envelopes over RemoteXPC, as the untrusted tunnel service on the USB link
/// expects: `{"mangledTypeName": "RemotePairing.ControlChannelMessageEnvelope", "value": envelope}`.
public final class XPCControlTransport: ControlTransport {
    public static let envelopeType = "RemotePairing.ControlChannelMessageEnvelope"
    public let connection: RemoteXPCConnection
    public var log: ((String) -> Void)?
    public private(set) var skipped: [XPCDict] = []

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    public func send(_ envelope: PairValue) async throws {
        log?("-> \(envelope)")
        try await connection.send(["mangledTypeName": .string(Self.envelopeType), "value": envelope.xpc], wantingReply: false)
    }

    public func receive() async throws -> PairValue {
        while true {
            let dictionary = try await connection.receiveDictionary(timeout: 600)
            if let value = dictionary["value"] {
                let envelope = PairValue(xpc: value)
                log?("<- \(envelope)")
                return envelope
            }
            log?("<- (not an envelope) \(dictionary.keys)")
            skipped.append(dictionary)
        }
    }

    public func close() {
        let connection = self.connection
        Task { await connection.close() }
    }
}

extension PairValue {
    public var xpc: XPCObject {
        switch self {
        case .dict(let entries):
            return .dictionary(XPCDict(entries.sorted { $0.key < $1.key }.map { ($0.key, $0.value.xpc) }))
        case .array(let items): return .array(items.map(\.xpc))
        case .string(let text): return .string(text)
        case .int(let value): return .int64(value)
        case .uint(let value): return .uint64(value)
        case .double(let value): return .double(value)
        case .bool(let value): return .bool(value)
        case .data(let data): return .data(data)
        case .null: return .null
        }
    }

    public init(xpc: XPCObject) {
        switch xpc {
        case .dictionary(let entries):
            var out: [String: PairValue] = [:]
            for (key, value) in entries { out[key] = PairValue(xpc: value) }
            self = .dict(out)
        case .array(let items): self = .array(items.map(PairValue.init(xpc:)))
        case .string(let text): self = .string(text)
        case .int64(let value): self = .int(value)
        case .uint64(let value): self = value <= UInt64(Int64.max) ? .int(Int64(value)) : .uint(value)
        case .double(let value): self = .double(value)
        case .bool(let value): self = .bool(value)
        case .data(let data): self = .data(data)
        case .uuid(let uuid): self = .string(uuid.uuidString)
        case .date(let nanoseconds): self = .int(nanoseconds)
        case .null: self = .null
        default: self = .string("\(xpc)")
        }
    }
}
