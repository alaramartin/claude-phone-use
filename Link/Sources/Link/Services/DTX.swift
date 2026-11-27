import Foundation

/// An argument in a DTX message's auxiliary section.
public enum DTXArgument: Equatable {
    case null
    case string(String)
    /// Raw bytes, usually an NSKeyedArchiver archive.
    case buffer(Data)
    case int32(UInt32)
    case int64(UInt64)
    case double(Double)

    /// An object archived with NSKeyedArchiver.
    public static func object(_ value: Any) -> DTXArgument {
        .buffer(DTXArchive.archive(value))
    }

    public var typeCode: UInt32 {
        switch self {
        case .null: return 10
        case .string: return 1
        case .buffer: return 2
        case .int32: return 3
        case .int64: return 6
        case .double: return 9
        }
    }

    /// The unarchived object, for a buffer that holds an archive.
    public var object: Any? {
        if case .buffer(let data) = self { return DTXArchive.unarchive(data) }
        return nil
    }
}

/// NSKeyedArchiver archives as DTX carries them.
public enum DTXArchive {
    public static func archive(_ value: Any) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.outputFormat = .binary
        archiver.encode(value, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    public static func unarchive(_ data: Data) -> Any? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        defer { unarchiver.finishDecoding() }
        return unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
    }
}

/// One DTX message: a 32-byte fragment header, a 16-byte payload header, the auxiliary
/// arguments and the payload (for a method call, the archived selector).
public struct DTXMessage: Equatable {
    public static let magic: UInt32 = 0x1F3D_5B79
    public static let headerLength = 32
    public static let payloadHeaderLength = 16
    public static let auxMagic: UInt64 = 0x1f0

    public enum Kind: UInt8 {
        case ok = 0
        case data = 1
        case dispatch = 2
        case object = 3
        case error = 4
        case barrier = 5
        case primitive = 6
        case compressed = 7
    }

    public var kind: UInt8
    public var identifier: UInt32
    public var conversationIndex: UInt32
    public var channel: Int32
    public var expectsReply: Bool
    public var arguments: [DTXArgument]
    public var payload: Data

    public init(kind: Kind, identifier: UInt32, conversationIndex: UInt32 = 0, channel: Int32, expectsReply: Bool,
                arguments: [DTXArgument] = [], payload: Data = Data()) {
        self.kind = kind.rawValue
        self.identifier = identifier
        self.conversationIndex = conversationIndex
        self.channel = channel
        self.expectsReply = expectsReply
        self.arguments = arguments
        self.payload = payload
    }

    /// A method call: the selector archived as the payload, the arguments in the auxiliary section.
    public static func call(_ selector: String, _ arguments: [DTXArgument] = [], identifier: UInt32, channel: Int32, expectsReply: Bool) -> DTXMessage {
        DTXMessage(kind: .dispatch, identifier: identifier, channel: channel, expectsReply: expectsReply,
                   arguments: arguments, payload: DTXArchive.archive(selector as NSString))
    }

    /// The empty OK reply to a message that expects one.
    public static func ok(replyingTo message: DTXMessage) -> DTXMessage {
        DTXMessage(kind: .ok, identifier: message.identifier, conversationIndex: message.conversationIndex + 1,
                   channel: message.channel, expectsReply: false)
    }

    public var selector: String? {
        guard kind == Kind.dispatch.rawValue else { return nil }
        return DTXArchive.unarchive(payload) as? String
    }

    /// The archived object an OBJECT or ERROR reply carries.
    public var object: Any? {
        payload.isEmpty ? nil : DTXArchive.unarchive(payload)
    }

    public static func encodeArguments(_ arguments: [DTXArgument]) -> Data {
        guard !arguments.isEmpty else { return Data() }
        var body = Data()
        for argument in arguments {
            body.appendLittleEndian(UInt32(10))
            body.appendLittleEndian(argument.typeCode)
            switch argument {
            case .null:
                break
            case .string(let s):
                let utf8 = Data(s.utf8)
                body.appendLittleEndian(UInt32(utf8.count))
                body.append(utf8)
            case .buffer(let d):
                body.appendLittleEndian(UInt32(d.count))
                body.append(d)
            case .int32(let v):
                body.appendLittleEndian(v)
            case .int64(let v):
                body.appendLittleEndian(v)
            case .double(let v):
                body.appendLittleEndian(v.bitPattern)
            }
        }
        var aux = Data()
        aux.appendLittleEndian(auxMagic)
        aux.appendLittleEndian(UInt64(body.count))
        aux.append(body)
        return aux
    }

    public static func decodeArguments(_ aux: Data) throws -> [DTXArgument] {
        guard !aux.isEmpty else { return [] }
        var reader = XPCReader(bytes: [UInt8](aux))
        _ = try reader.u64()
        let length = Int(try reader.u64())
        guard 16 + length <= aux.count else { throw XPCCodingError.badLength(at: 8) }
        reader.limit = 16 + length
        var arguments: [DTXArgument] = []
        while reader.offset < reader.limit {
            var type = try reader.u32()
            if type == 10 {
                type = try reader.u32()
            }
            switch type {
            case 10: arguments.append(.null)
            case 1:
                let n = Int(try reader.u32())
                arguments.append(.string(String(decoding: try reader.take(n), as: UTF8.self)))
            case 2:
                let n = Int(try reader.u32())
                arguments.append(.buffer(Data(try reader.take(n))))
            case 3: arguments.append(.int32(try reader.u32()))
            case 4, 6: arguments.append(.int64(try reader.u64()))
            case 9: arguments.append(.double(Double(bitPattern: try reader.u64())))
            default: throw XPCCodingError.unsupportedType(type, at: reader.offset - 4)
            }
        }
        return arguments
    }

    /// The message as one fragment.
    public func encoded() -> Data {
        let aux = Self.encodeArguments(arguments)
        var out = Data()
        out.appendLittleEndian(Self.magic)
        out.appendLittleEndian(UInt32(Self.headerLength))
        out.appendLittleEndian(UInt16(0))
        out.appendLittleEndian(UInt16(1))
        out.appendLittleEndian(UInt32(Self.payloadHeaderLength + aux.count + payload.count))
        out.appendLittleEndian(identifier)
        out.appendLittleEndian(conversationIndex)
        out.appendLittleEndian(channel)
        out.appendLittleEndian(UInt32(expectsReply ? 1 : 0))
        out.append(kind)
        out.append(expectsReply && kind == Kind.dispatch.rawValue ? 0x10 : 0)
        out.append(0)
        out.append(0)
        out.appendLittleEndian(UInt32(aux.count))
        out.appendLittleEndian(UInt32(aux.count + payload.count))
        out.appendLittleEndian(UInt32(0))
        out.append(aux)
        out.append(payload)
        return out
    }

    /// Parses an assembled message body (payload header onwards) with the fields of its fragment header.
    public static func decode(body: Data, identifier: UInt32, conversationIndex: UInt32, channel: Int32, expectsReply: Bool) throws -> DTXMessage {
        guard body.count >= payloadHeaderLength else { throw XPCCodingError.truncated(at: body.count) }
        var reader = XPCReader(bytes: [UInt8](body.prefix(payloadHeaderLength)))
        let typeWord = try reader.u32()
        let auxLength = Int(try reader.u32())
        let total = Int(try reader.u32())
        guard payloadHeaderLength + total <= body.count, auxLength <= total else { throw XPCCodingError.badLength(at: 4) }
        let start = body.startIndex + payloadHeaderLength
        let aux = Data(body[start..<start + auxLength])
        let payload = Data(body[start + auxLength..<start + total])
        var message = DTXMessage(kind: .ok, identifier: identifier, conversationIndex: conversationIndex, channel: channel,
                                 expectsReply: expectsReply, arguments: try decodeArguments(aux), payload: payload)
        message.kind = UInt8(typeWord & 0xff)
        return message
    }
}

/// Reassembles DTX messages from a byte stream's fragments.
public struct DTXFragmentReader {
    private var buffer = Data()
    private var pending: [UInt32: (count: Int, received: Int, body: Data)] = [:]

    public init() {}

    public mutating func append(_ data: Data) { buffer.append(data) }

    public mutating func next() throws -> DTXMessage? {
        while true {
            guard buffer.count >= DTXMessage.headerLength else { return nil }
            var reader = XPCReader(bytes: [UInt8](buffer.prefix(DTXMessage.headerLength)))
            let magic = try reader.u32()
            guard magic == DTXMessage.magic else { throw XPCCodingError.badMagic(magic) }
            let headerLength = Int(try reader.u32())
            let index = Int(try reader.u16())
            let count = Int(try reader.u16())
            let dataLength = Int(try reader.u32())
            let identifier = try reader.u32()
            let conversation = try reader.u32()
            let channel = Int32(bitPattern: try reader.u32())
            let expectsReply = try reader.u32() & 1 != 0

            if count > 1 && index == 0 {
                guard buffer.count >= headerLength else { return nil }
                buffer.removeFirst(headerLength)
                pending[identifier] = (count, 1, Data())
                continue
            }
            guard buffer.count >= headerLength + dataLength else { return nil }
            let body = Data(buffer[buffer.startIndex + headerLength..<buffer.startIndex + headerLength + dataLength])
            buffer.removeFirst(headerLength + dataLength)

            if count > 1 {
                guard var entry = pending[identifier] else { continue }
                entry.body.append(body)
                entry.received += 1
                if entry.received < entry.count {
                    pending[identifier] = entry
                    continue
                }
                pending[identifier] = nil
                return try DTXMessage.decode(body: entry.body, identifier: identifier, conversationIndex: conversation,
                                             channel: channel, expectsReply: expectsReply)
            }
            return try DTXMessage.decode(body: body, identifier: identifier, conversationIndex: conversation,
                                         channel: channel, expectsReply: expectsReply)
        }
    }
}

public enum DTXError: Error, CustomStringConvertible {
    case remoteError(String)
    case closed

    public var description: String {
        switch self {
        case .remoteError(let text): return "the device answered with an error: \(text)"
        case .closed: return "the DTX connection closed"
        }
    }
}

/// A DTX connection: method calls with replies matched by identifier, and the device's own calls
/// delivered in order through `incoming`.
public actor DTXConnection {
    public static let hostCapabilities: [String: Any] = [
        "com.apple.private.DTXBlockCompression": 0,
        "com.apple.private.DTXConnection": 1,
    ]

    private let stream: ByteStream
    private var reader = DTXFragmentReader()
    private var nextIdentifier: UInt32 = 1
    private var waiting: [UInt32: CheckedContinuation<DTXMessage, Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var failure: Error?
    private var nextChannel: Int32 = 1

    public nonisolated let incoming = AsyncQueue<DTXMessage>()
    /// Objects to answer the device's own calls with, by selector. Other calls that expect a reply get an empty OK.
    private var answers: [String: Any] = [:]
    /// The capabilities the device published, once its first message has arrived.
    public private(set) var deviceCapabilities: [String: Any]?
    public var log: ((String) -> Void)?

    public init(stream: ByteStream) {
        self.stream = stream
    }

    public func setLog(_ log: @escaping (String) -> Void) { self.log = log }

    public func answer(_ selector: String, with object: Any) { answers[selector] = object }

    /// Starts reading and publishes the host's capabilities on channel 0.
    public func start() async throws {
        readerTask = Task { await self.readLoop() }
        try await send(.call("_notifyOfPublishedCapabilities:", [.object(Self.hostCapabilities as NSDictionary)],
                             identifier: takeIdentifier(), channel: 0, expectsReply: false))
    }

    /// Waits for the device's `_notifyOfPublishedCapabilities:`.
    public func waitForCapabilities(timeout: Double = 5) async throws -> [String: Any] {
        try await withTimeout(timeout, "the device's DTX capabilities") {
            while true {
                if let caps = await self.deviceCapabilities { return caps }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    private func takeIdentifier() -> UInt32 {
        defer { nextIdentifier += 1 }
        return nextIdentifier
    }

    public func send(_ message: DTXMessage) async throws {
        if let failure { throw failure }
        log?("send ch \(message.channel) id \(message.identifier) \(message.selector ?? "kind \(message.kind)")")
        try await stream.write(message.encoded())
    }

    /// Calls a method on a channel. With `expectsReply`, waits for the reply and returns it.
    @discardableResult
    public func call(_ selector: String, _ arguments: [DTXArgument] = [], channel: Int32 = 0, expectsReply: Bool = true,
                     timeout: Double = 10) async throws -> DTXMessage? {
        let id = takeIdentifier()
        let message = DTXMessage.call(selector, arguments, identifier: id, channel: channel, expectsReply: expectsReply)
        guard expectsReply else {
            try await send(message)
            return nil
        }
        try await send(message)
        let reply = try await withTimeout(timeout, "the reply to \(selector)") {
            try await self.awaitReply(id)
        }
        if reply.kind == DTXMessage.Kind.error.rawValue {
            throw DTXError.remoteError(String(describing: reply.object ?? "unknown"))
        }
        return reply
    }

    private func awaitReply(_ id: UInt32) async throws -> DTXMessage {
        if let failure { throw failure }
        return try await withCheckedThrowingContinuation { waiting[id] = $0 }
    }

    /// Opens a named service channel and returns its code.
    public func openChannel(_ identifier: String) async throws -> Int32 {
        let code = nextChannel
        nextChannel += 1
        try await call("_requestChannelWithCode:identifier:", [.int32(UInt32(code)), .object(identifier as NSString)])
        return code
    }

    public func close() {
        readerTask?.cancel()
        stream.close()
        fail(DTXError.closed)
    }

    private func readLoop() async {
        do {
            while !Task.isCancelled {
                while let message = try reader.next() {
                    try await handle(message)
                }
                let chunk = try await stream.readSome(max: 131_072)
                if chunk.isEmpty { throw DTXError.closed }
                reader.append(chunk)
            }
        } catch {
            fail(error)
        }
    }

    private func handle(_ message: DTXMessage) async throws {
        log?("recv ch \(message.channel) id \(message.identifier) conv \(message.conversationIndex) \(message.selector ?? "kind \(message.kind)")")
        if message.conversationIndex > 0, let waiter = waiting.removeValue(forKey: message.identifier) {
            waiter.resume(returning: message)
            return
        }
        if message.selector == "_notifyOfPublishedCapabilities:" {
            deviceCapabilities = (message.arguments.first?.object as? [String: Any]) ?? [:]
        }
        if message.expectsReply, message.conversationIndex == 0 {
            if let selector = message.selector, let object = answers[selector] {
                try await send(DTXMessage(kind: .object, identifier: message.identifier, conversationIndex: 1, channel: message.channel,
                                          expectsReply: false, payload: DTXArchive.archive(object)))
            } else {
                try await send(.ok(replyingTo: message))
            }
        }
        if message.conversationIndex == 0 {
            incoming.push(message)
        }
    }

    private func fail(_ error: Error) {
        if failure == nil { failure = error }
        incoming.finish(error)
        let waiters = waiting
        waiting = [:]
        waiters.values.forEach { $0.resume(throwing: error) }
    }
}
