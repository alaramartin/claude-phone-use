import Foundation

/// One RemoteXPC message as it travels in HTTP/2 DATA frames:
/// magic 0x29B00B92, flags, body size and message id (all little-endian), then the body.
/// A non-empty body is the payload magic 0x42133742, protocol version 5 and one XPC object.
public struct XPCMessage: Equatable {
    public static let magic: UInt32 = 0x29B0_0B92
    public static let payloadMagic: UInt32 = 0x4213_3742
    public static let payloadVersion: UInt32 = 5
    public static let headerLength = 24

    public struct Flags: OptionSet, Equatable, CustomStringConvertible {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let alwaysSet = Flags(rawValue: 0x1)
        public static let ping = Flags(rawValue: 0x2)
        public static let dataPresent = Flags(rawValue: 0x100)
        public static let rootChannelOpen = Flags(rawValue: 0x200)
        public static let wantingReply = Flags(rawValue: 0x10000)
        public static let reply = Flags(rawValue: 0x20000)
        public static let fileTransferRequest = Flags(rawValue: 0x100000)
        public static let fileTransferResponse = Flags(rawValue: 0x200000)
        public static let initHandshake = Flags(rawValue: 0x400000)

        public var description: String { String(format: "0x%x", rawValue) }
    }

    public var flags: Flags
    public var messageID: UInt64
    public var body: XPCObject?

    public init(flags: Flags, messageID: UInt64, body: XPCObject? = nil) {
        self.flags = flags
        self.messageID = messageID
        self.body = body
    }

    /// A request carrying `dictionary`, with the flags RemoteXPC peers expect.
    public static func request(_ dictionary: XPCDict, messageID: UInt64, wantingReply: Bool) -> XPCMessage {
        var flags: Flags = .alwaysSet
        if !dictionary.isEmpty { flags.insert(.dataPresent) }
        if wantingReply { flags.insert(.wantingReply) }
        return XPCMessage(flags: flags, messageID: messageID, body: .dictionary(dictionary))
    }

    public func encoded() -> Data {
        var bodyBytes = Data()
        if let body {
            bodyBytes.appendLittleEndian(Self.payloadMagic)
            bodyBytes.appendLittleEndian(Self.payloadVersion)
            XPCCoding.encode(body, into: &bodyBytes)
        }
        var out = Data(capacity: Self.headerLength + bodyBytes.count)
        out.appendLittleEndian(Self.magic)
        out.appendLittleEndian(flags.rawValue)
        out.appendLittleEndian(UInt64(bodyBytes.count))
        out.appendLittleEndian(messageID)
        out.append(bodyBytes)
        return out
    }

    /// Parses one message from the front of `buffer`. Returns nil if the buffer doesn't hold a whole message yet.
    public static func parse(_ buffer: Data) throws -> (message: XPCMessage, consumed: Int)? {
        guard buffer.count >= headerLength else { return nil }
        var header = XPCReader(bytes: [UInt8](buffer.prefix(headerLength)))
        let magic = try header.u32()
        guard magic == Self.magic else { throw XPCCodingError.badMagic(magic) }
        let flags = Flags(rawValue: try header.u32())
        let size = try header.u64()
        let messageID = try header.u64()
        guard size <= UInt64(Int32.max) else { throw XPCCodingError.badLength(at: 8) }
        let total = headerLength + Int(size)
        guard buffer.count >= total else { return nil }

        var body: XPCObject?
        if size > 0 {
            let start = buffer.startIndex + headerLength
            var reader = XPCReader(bytes: [UInt8](buffer[start..<start + Int(size)]))
            let payloadMagic = try reader.u32()
            guard payloadMagic == Self.payloadMagic else { throw XPCCodingError.badMagic(payloadMagic) }
            _ = try reader.u32()
            body = try reader.object()
        }
        return (XPCMessage(flags: flags, messageID: messageID, body: body), total)
    }
}
