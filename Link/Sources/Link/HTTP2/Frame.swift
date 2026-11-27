import Foundation

/// One HTTP/2 frame (RFC 9113 section 4.1): a 9-byte header and its payload.
public struct HTTP2Frame: Equatable {
    public enum Kind: UInt8 {
        case data = 0x0
        case headers = 0x1
        case priority = 0x2
        case rstStream = 0x3
        case settings = 0x4
        case pushPromise = 0x5
        case ping = 0x6
        case goaway = 0x7
        case windowUpdate = 0x8
        case continuation = 0x9
    }

    public struct Flags: OptionSet, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let endStream = Flags(rawValue: 0x1)
        public static let ack = Flags(rawValue: 0x1)
        public static let endHeaders = Flags(rawValue: 0x4)
        public static let padded = Flags(rawValue: 0x8)
        public static let priority = Flags(rawValue: 0x20)
    }

    public enum Setting: UInt16 {
        case headerTableSize = 0x1
        case enablePush = 0x2
        case maxConcurrentStreams = 0x3
        case initialWindowSize = 0x4
        case maxFrameSize = 0x5
        case maxHeaderListSize = 0x6
    }

    public static let connectionPreface = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
    public static let headerLength = 9
    public static let defaultMaxFrameSize = 16_384

    /// The raw type byte, kept so frames of unknown types can be skipped.
    public var type: UInt8
    public var flags: Flags
    public var streamID: UInt32
    public var payload: Data

    public init(type: UInt8, flags: Flags = [], streamID: UInt32, payload: Data = Data()) {
        self.type = type
        self.flags = flags
        self.streamID = streamID & 0x7fff_ffff
        self.payload = payload
    }

    public init(_ kind: Kind, flags: Flags = [], streamID: UInt32, payload: Data = Data()) {
        self.init(type: kind.rawValue, flags: flags, streamID: streamID, payload: payload)
    }

    public var kind: Kind? { Kind(rawValue: type) }

    public func encoded() -> Data {
        var out = Data(capacity: Self.headerLength + payload.count)
        let length = UInt32(payload.count)
        out.append(UInt8((length >> 16) & 0xff))
        out.append(UInt8((length >> 8) & 0xff))
        out.append(UInt8(length & 0xff))
        out.append(type)
        out.append(flags.rawValue)
        out.appendBigEndian(streamID & 0x7fff_ffff)
        out.append(payload)
        return out
    }

    /// Parses one frame from the front of `buffer`. Returns nil if the buffer doesn't hold a whole frame yet.
    public static func parse(_ buffer: Data) -> (frame: HTTP2Frame, consumed: Int)? {
        guard buffer.count >= headerLength else { return nil }
        let b = [UInt8](buffer.prefix(headerLength))
        let length = Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2])
        guard buffer.count >= headerLength + length else { return nil }
        let streamID = (UInt32(b[5]) << 24 | UInt32(b[6]) << 16 | UInt32(b[7]) << 8 | UInt32(b[8])) & 0x7fff_ffff
        let start = buffer.startIndex + headerLength
        let payload = Data(buffer[start..<start + length])
        return (HTTP2Frame(type: b[3], flags: Flags(rawValue: b[4]), streamID: streamID, payload: payload), headerLength + length)
    }

    // MARK: Building frames

    public static func settings(_ values: [(Setting, UInt32)]) -> HTTP2Frame {
        var payload = Data()
        for (setting, value) in values {
            payload.appendBigEndian(setting.rawValue)
            payload.appendBigEndian(value)
        }
        return HTTP2Frame(.settings, streamID: 0, payload: payload)
    }

    public static let settingsAck = HTTP2Frame(.settings, flags: .ack, streamID: 0)

    public static func windowUpdate(streamID: UInt32, increment: UInt32) -> HTTP2Frame {
        var payload = Data()
        payload.appendBigEndian(increment & 0x7fff_ffff)
        return HTTP2Frame(.windowUpdate, streamID: streamID, payload: payload)
    }

    /// A HEADERS frame with an empty header block, which is all RemoteXPC needs to open a stream.
    public static func emptyHeaders(streamID: UInt32) -> HTTP2Frame {
        HTTP2Frame(.headers, flags: .endHeaders, streamID: streamID)
    }

    public static func data(streamID: UInt32, _ payload: Data, endStream: Bool = false) -> HTTP2Frame {
        HTTP2Frame(.data, flags: endStream ? .endStream : [], streamID: streamID, payload: payload)
    }

    // MARK: Reading frames

    /// The (setting id, value) pairs of a SETTINGS frame.
    public var settingsValues: [(UInt16, UInt32)] {
        var values: [(UInt16, UInt32)] = []
        let b = [UInt8](payload)
        var i = 0
        while i + 6 <= b.count {
            let id = UInt16(b[i]) << 8 | UInt16(b[i + 1])
            let value = UInt32(b[i + 2]) << 24 | UInt32(b[i + 3]) << 16 | UInt32(b[i + 4]) << 8 | UInt32(b[i + 5])
            values.append((id, value))
            i += 6
        }
        return values
    }

    public var windowIncrement: UInt32? {
        guard payload.count >= 4 else { return nil }
        let b = [UInt8](payload.prefix(4))
        return (UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])) & 0x7fff_ffff
    }

    /// The bytes a DATA frame carries, with any padding removed.
    public var dataBytes: Data {
        guard flags.contains(.padded), let padLength = payload.first.map(Int.init) else { return payload }
        let start = payload.startIndex + 1
        let end = max(start, payload.endIndex - padLength)
        return Data(payload[start..<end])
    }

    /// The error code of an RST_STREAM or GOAWAY frame.
    public var errorCode: UInt32? {
        let offset = kind == .goaway ? 4 : 0
        guard payload.count >= offset + 4 else { return nil }
        let b = [UInt8](payload.dropFirst(offset).prefix(4))
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
