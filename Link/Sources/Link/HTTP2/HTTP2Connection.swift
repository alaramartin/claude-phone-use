import Foundation

public enum HTTP2Error: Error, CustomStringConvertible {
    case goaway(errorCode: UInt32, debug: String)
    case streamReset(streamID: UInt32, errorCode: UInt32)
    case protocolError(String)

    public var description: String {
        switch self {
        case .goaway(let code, let debug): return "the peer sent GOAWAY (error \(code))" + (debug.isEmpty ? "" : ": \(debug)")
        case .streamReset(let id, let code): return "the peer reset stream \(id) (error \(code))"
        case .protocolError(let what): return "HTTP/2 protocol error: \(what)"
        }
    }
}

/// The client side of an HTTP/2 connection, reduced to what RemoteXPC uses: streams opened with
/// empty HEADERS frames that then carry DATA both ways. Header blocks from the peer are ignored,
/// so no HPACK is needed.
public actor HTTP2Connection {
    public enum Event {
        case data(streamID: UInt32, bytes: Data, endStream: Bool)
        case reset(streamID: UInt32, errorCode: UInt32)
    }

    public static let localInitialWindow: UInt32 = 16 * 1024 * 1024
    private static let windowUpdateThreshold = 1024 * 1024

    private let stream: ByteStream
    private var inbound = Data()
    private var readerTask: Task<Void, Never>?
    private var failure: Error?
    private var closed = false

    private var connectionSendWindow = 65_535
    private var streamSendWindows: [UInt32: Int] = [:]
    private var peerInitialWindow = 65_535
    private var peerMaxFrameSize = HTTP2Frame.defaultMaxFrameSize
    private var windowWaiters: [CheckedContinuation<Void, Error>] = []

    private var connectionUnacknowledged = 0
    private var streamUnacknowledged: [UInt32: Int] = [:]

    private var peerSettingsSeen = false
    private var settingsWaiters: [CheckedContinuation<Void, Error>] = []

    private var peerOpenedStreams: Set<UInt32> = []
    private var headersWaiters: [UInt32: [CheckedContinuation<Void, Error>]] = [:]

    private let sendLock = AsyncLock()

    /// DATA and RST_STREAM events in arrival order. It ends with the error that ended the connection.
    public nonisolated let events = AsyncQueue<Event>()

    public init(stream: ByteStream) {
        self.stream = stream
    }

    /// Writes the client preface, our SETTINGS and a connection WINDOW_UPDATE, then starts reading frames.
    public func start() async throws {
        var opening = HTTP2Frame.connectionPreface
        opening.append(HTTP2Frame.settings([
            (.maxConcurrentStreams, 100),
            (.initialWindowSize, Self.localInitialWindow),
        ]).encoded())
        opening.append(HTTP2Frame.windowUpdate(streamID: 0, increment: Self.localInitialWindow - 65_535).encoded())
        try await stream.write(opening)
        readerTask = Task { await self.readLoop() }
    }

    /// Waits for the peer's first SETTINGS frame, which the reader acknowledges.
    public func waitForPeerSettings(timeout: Double = 5) async throws {
        if peerSettingsSeen { return }
        if let failure { throw failure }
        try await withTimeout(timeout, "the peer's HTTP/2 SETTINGS") {
            try await self.awaitSettings()
        }
    }

    private func awaitSettings() async throws {
        if peerSettingsSeen { return }
        if let failure { throw failure }
        try await withCheckedThrowingContinuation { settingsWaiters.append($0) }
    }

    /// Waits up to `timeout` for the peer's HEADERS on `streamID`. Returns whether they came.
    /// RemoteXPC peers answer each stream we open with their own HEADERS, and an iPhone resets a
    /// stream that carries our DATA before it has sent them.
    @discardableResult
    public func waitForPeerHeaders(on streamID: UInt32, timeout: Double = 2) async throws -> Bool {
        if peerOpenedStreams.contains(streamID) { return true }
        if let failure { throw failure }
        do {
            try await withTimeout(timeout, "the peer's HEADERS on stream \(streamID)") {
                try await self.awaitHeaders(streamID)
            }
            return true
        } catch StreamError.timedOut {
            return false
        }
    }

    private func awaitHeaders(_ streamID: UInt32) async throws {
        if peerOpenedStreams.contains(streamID) { return }
        if let failure { throw failure }
        try await withCheckedThrowingContinuation { headersWaiters[streamID, default: []].append($0) }
    }

    public func send(_ frame: HTTP2Frame) async throws {
        if let failure { throw failure }
        try await stream.write(frame.encoded())
    }

    /// Opens a stream by sending an empty HEADERS frame.
    public func openStream(_ streamID: UInt32) async throws {
        if streamSendWindows[streamID] == nil { streamSendWindows[streamID] = peerInitialWindow }
        try await send(.emptyHeaders(streamID: streamID))
    }

    /// Sends `bytes` on a stream as DATA frames, split to the peer's frame size and flow-control windows.
    /// Concurrent calls are queued, so one call's bytes are never interleaved with another's.
    public func sendData(_ bytes: Data, on streamID: UInt32, endStream: Bool = false) async throws {
        await sendLock.lock()
        do {
            try await sendDataHoldingLock(bytes, on: streamID, endStream: endStream)
            await sendLock.unlock()
        } catch {
            await sendLock.unlock()
            throw error
        }
    }

    private func sendDataHoldingLock(_ bytes: Data, on streamID: UInt32, endStream: Bool) async throws {
        if streamSendWindows[streamID] == nil { streamSendWindows[streamID] = peerInitialWindow }

        var offset = bytes.startIndex
        if bytes.isEmpty {
            try await send(.data(streamID: streamID, Data(), endStream: endStream))
            return
        }
        while offset < bytes.endIndex {
            if let failure { throw failure }
            let window = min(connectionSendWindow, streamSendWindows[streamID] ?? 0)
            if window <= 0 {
                try await withCheckedThrowingContinuation { windowWaiters.append($0) }
                continue
            }
            var batch = Data()
            while offset < bytes.endIndex {
                let available = min(connectionSendWindow, streamSendWindows[streamID] ?? 0)
                if available <= 0 { break }
                let size = min(peerMaxFrameSize, available, bytes.endIndex - offset)
                let chunk = Data(bytes[offset..<offset + size])
                offset += size
                connectionSendWindow -= size
                streamSendWindows[streamID, default: 0] -= size
                batch.append(HTTP2Frame.data(streamID: streamID, chunk, endStream: endStream && offset == bytes.endIndex).encoded())
            }
            if !batch.isEmpty { try await stream.write(batch) }
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        readerTask?.cancel()
        stream.close()
        fail(StreamError.closed)
    }

    // MARK: Reading

    private func readLoop() async {
        do {
            while !Task.isCancelled {
                while let (frame, consumed) = HTTP2Frame.parse(inbound) {
                    inbound.removeFirst(consumed)
                    try await handle(frame)
                }
                let chunk = try await stream.readSome(max: 65_536)
                if chunk.isEmpty { throw StreamError.closed }
                inbound.append(chunk)
            }
        } catch {
            fail(error)
        }
    }

    private func handle(_ frame: HTTP2Frame) async throws {
        switch frame.kind {
        case .data:
            let bytes = frame.dataBytes
            if !frame.payload.isEmpty { try await acknowledge(frame.payload.count, on: frame.streamID) }
            events.push(.data(streamID: frame.streamID, bytes: bytes, endStream: frame.flags.contains(.endStream)))
        case .settings:
            guard !frame.flags.contains(.ack) else { return }
            for (id, value) in frame.settingsValues {
                switch HTTP2Frame.Setting(rawValue: id) {
                case .initialWindowSize:
                    let delta = Int(value) - peerInitialWindow
                    peerInitialWindow = Int(value)
                    for key in streamSendWindows.keys { streamSendWindows[key, default: 0] += delta }
                case .maxFrameSize:
                    peerMaxFrameSize = Int(value)
                default:
                    break
                }
            }
            try await send(.settingsAck)
            peerSettingsSeen = true
            let waiters = settingsWaiters
            settingsWaiters = []
            waiters.forEach { $0.resume() }
            wakeWindowWaiters()
        case .windowUpdate:
            guard let increment = frame.windowIncrement else { return }
            if frame.streamID == 0 {
                connectionSendWindow += Int(increment)
            } else {
                streamSendWindows[frame.streamID, default: peerInitialWindow] += Int(increment)
            }
            wakeWindowWaiters()
        case .ping:
            if !frame.flags.contains(.ack) {
                try await send(HTTP2Frame(.ping, flags: .ack, streamID: 0, payload: frame.payload))
            }
        case .rstStream:
            events.push(.reset(streamID: frame.streamID, errorCode: frame.errorCode ?? 0))
        case .goaway:
            let debug = String(decoding: frame.payload.dropFirst(8), as: UTF8.self)
            throw HTTP2Error.goaway(errorCode: frame.errorCode ?? 0, debug: debug)
        case .headers:
            peerOpenedStreams.insert(frame.streamID)
            let waiters = headersWaiters.removeValue(forKey: frame.streamID) ?? []
            waiters.forEach { $0.resume() }
        case .continuation, .priority, .pushPromise, .none:
            break
        }
    }

    private func acknowledge(_ count: Int, on streamID: UInt32) async throws {
        connectionUnacknowledged += count
        streamUnacknowledged[streamID, default: 0] += count
        if connectionUnacknowledged >= Self.windowUpdateThreshold {
            try await send(.windowUpdate(streamID: 0, increment: UInt32(connectionUnacknowledged)))
            connectionUnacknowledged = 0
        }
        if let pending = streamUnacknowledged[streamID], pending >= Self.windowUpdateThreshold {
            try await send(.windowUpdate(streamID: streamID, increment: UInt32(pending)))
            streamUnacknowledged[streamID] = 0
        }
    }

    private func wakeWindowWaiters() {
        let waiters = windowWaiters
        windowWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func fail(_ error: Error) {
        if failure == nil { failure = error }
        events.finish(failure ?? error)
        let waiters = windowWaiters + settingsWaiters + headersWaiters.values.flatMap { $0 }
        windowWaiters = []
        settingsWaiters = []
        headersWaiters = [:]
        waiters.forEach { $0.resume(throwing: failure ?? error) }
    }
}

/// A first-in, first-out lock for async code.
actor AsyncLock {
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !held {
            held = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty {
            held = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
