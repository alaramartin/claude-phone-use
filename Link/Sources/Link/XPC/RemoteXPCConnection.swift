import Foundation

public enum RemoteXPCError: Error, CustomStringConvertible {
    case notADictionary(XPCObject)
    case closed

    public var description: String {
        switch self {
        case .notADictionary(let object): return "RemoteXPC message body is not a dictionary: \(object)"
        case .closed: return "the RemoteXPC connection closed"
        }
    }
}

/// A RemoteXPC connection: XPC messages over HTTP/2, with requests on the root stream (1)
/// and the peer's replies arriving on the reply stream (3).
public actor RemoteXPCConnection {
    public static let rootStream: UInt32 = 1
    public static let replyStream: UInt32 = 3

    public struct Received {
        public var streamID: UInt32
        public var message: XPCMessage
    }

    public let http2: HTTP2Connection
    private var nextRootMessageID: UInt64 = 0
    private var partial: [UInt32: Data] = [:]
    private var ready: [Received] = []
    private let receiveLock = AsyncLock()

    /// Every frame-level message seen, for tracing a session.
    public var log: ((String) -> Void)?

    public init(stream: ByteStream) {
        http2 = HTTP2Connection(stream: stream)
    }

    public func setLog(_ log: @escaping (String) -> Void) { self.log = log }

    /// Sets up the HTTP/2 connection and the two RemoteXPC channels.
    public func connect(timeout: Double = 5) async throws {
        try await http2.start()
        try await http2.waitForPeerSettings(timeout: timeout)
        try await http2.openStream(Self.rootStream)
        let rootAnswered = try await http2.waitForPeerHeaders(on: Self.rootStream)
        log?("peer HEADERS on stream \(Self.rootStream): \(rootAnswered ? "yes" : "none within 2 s")")
        try await sendRaw(.request([:], messageID: 0, wantingReply: false), on: Self.rootStream)
        nextRootMessageID = 1
        try await sendRaw(XPCMessage(flags: [.alwaysSet, .rootChannelOpen], messageID: 0), on: Self.rootStream)
        try await http2.openStream(Self.replyStream)
        let replyAnswered = try await http2.waitForPeerHeaders(on: Self.replyStream)
        log?("peer HEADERS on stream \(Self.replyStream): \(replyAnswered ? "yes" : "none within 2 s")")
        try await sendRaw(XPCMessage(flags: [.alwaysSet, .initHandshake], messageID: 0), on: Self.replyStream)
    }

    /// Sends a dictionary on the root stream and returns the message id used.
    @discardableResult
    public func send(_ dictionary: XPCDict, wantingReply: Bool = true) async throws -> UInt64 {
        let id = nextRootMessageID
        nextRootMessageID += 1
        try await sendRaw(.request(dictionary, messageID: id, wantingReply: wantingReply), on: Self.rootStream)
        return id
    }

    public func sendRaw(_ message: XPCMessage, on streamID: UInt32) async throws {
        log?("send stream \(streamID) flags \(message.flags) id \(message.messageID)")
        try await http2.sendData(message.encoded(), on: streamID)
    }

    /// Returns the next message with a non-empty dictionary body, from either stream.
    public func receiveDictionary(timeout: Double = 10) async throws -> XPCDict {
        try await withTimeout(timeout, "a RemoteXPC message") {
            while true {
                let received = try await self.receive()
                guard let body = received.message.body else { continue }
                guard case .dictionary(let d) = body else { throw RemoteXPCError.notADictionary(body) }
                if d.isEmpty { continue }
                return d
            }
        }
    }

    /// Sends a request and waits for the next dictionary that comes back.
    public func request(_ dictionary: XPCDict, timeout: Double = 10) async throws -> XPCDict {
        try await send(dictionary, wantingReply: true)
        return try await receiveDictionary(timeout: timeout)
    }

    /// Returns the next whole message from any stream, empty ones included.
    public func receive() async throws -> Received {
        await receiveLock.lock()
        do {
            let result = try await receiveHoldingLock()
            await receiveLock.unlock()
            return result
        } catch {
            await receiveLock.unlock()
            throw error
        }
    }

    private func receiveHoldingLock() async throws -> Received {
        while ready.isEmpty {
            let event = try await http2.events.next()
            switch event {
            case .data(let streamID, let bytes, _):
                var buffer = partial[streamID, default: Data()]
                buffer.append(bytes)
                while let (message, consumed) = try XPCMessage.parse(buffer) {
                    buffer.removeFirst(consumed)
                    log?("recv stream \(streamID) flags \(message.flags) id \(message.messageID) body \(message.body == nil ? "none" : "\(message.body!)")")
                    ready.append(Received(streamID: streamID, message: message))
                }
                partial[streamID] = buffer
            case .reset(let streamID, let code):
                throw HTTP2Error.streamReset(streamID: streamID, errorCode: code)
            }
        }
        return ready.removeFirst()
    }

    public func close() async {
        await http2.close()
    }
}
