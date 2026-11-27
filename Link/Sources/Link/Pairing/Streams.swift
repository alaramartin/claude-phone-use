import Foundation
import Network

/// A reliable, ordered byte stream: a TCP socket, a TLS session, or a TCP connection inside the tunnel.
public protocol ByteStream: AnyObject {
    /// Waits for at least one byte and returns up to `max` bytes. Empty data means the peer closed its side.
    func readSome(max: Int) async throws -> Data
    func write(_ data: Data) async throws
    func close()
}

public enum StreamError: Error, CustomStringConvertible, Equatable {
    case closed
    case timedOut(String)
    case failed(String)

    public var description: String {
        switch self {
        case .closed: return "the stream closed"
        case .timedOut(let what): return "timed out: \(what)"
        case .failed(let why): return why
        }
    }
}

/// Reads exact byte counts from a stream, keeping whatever arrives past them for the next read.
public final class StreamReader {
    public let stream: ByteStream
    private var buffer = Data()

    public init(_ stream: ByteStream) {
        self.stream = stream
    }

    public func read(exactly count: Int) async throws -> Data {
        while buffer.count < count {
            let more = try await stream.readSome(max: max(65536, count - buffer.count))
            if more.isEmpty { throw StreamError.closed }
            buffer.append(more)
        }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }

    /// Returns buffered bytes first, then whatever the stream gives. Empty data means the peer closed.
    public func readSome(max: Int) async throws -> Data {
        if !buffer.isEmpty {
            let out = Data(buffer.prefix(max))
            buffer = Data(buffer.dropFirst(out.count))
            return out
        }
        return try await stream.readSome(max: max)
    }
}

/// Runs an async operation with a deadline. At the deadline it throws at once and cancels the
/// operation, without waiting for an operation that does not stop when cancelled.
public func withTimeout<T>(_ seconds: Double, _ what: String, _ body: @escaping () async throws -> T) async throws -> T {
    let once = Once()
    let box = TaskBox()
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let work = Task {
            do {
                let value = try await body()
                once.run { continuation.resume(returning: value) }
            } catch {
                once.run { continuation.resume(throwing: error) }
            }
            box.timer?.cancel()
        }
        box.timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            once.run { continuation.resume(throwing: StreamError.timedOut(what)) }
            work.cancel()
        }
    }
}

private final class TaskBox: @unchecked Sendable {
    var timer: Task<Void, Never>?
}

/// A TCP connection through Network.framework.
public final class SocketStream: ByteStream {
    public let connection: NWConnection
    private let queue = DispatchQueue(label: "link.socket")

    init(connection: NWConnection) {
        self.connection = connection
    }

    public static func connect(host: String, port: UInt16, timeout: Double = 10) async throws -> SocketStream {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw StreamError.failed("bad port \(port)") }
        let parameters = NWParameters.tcp
        if let options = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            options.noDelay = true
            options.enableKeepalive = true
        }
        let stream = SocketStream(connection: NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters))
        try await withTimeout(timeout, "connecting to \(host):\(port)") {
            try await stream.startConnection()
        }
        return stream
    }

    func startConnection() async throws {
        let once = Once()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        once.run { continuation.resume() }
                    case .failed(let error):
                        once.run { continuation.resume(throwing: StreamError.failed("connect failed: \(error)")) }
                    case .waiting(let error):
                        once.run { continuation.resume(throwing: StreamError.failed("connect waiting: \(error)")) }
                    case .cancelled:
                        once.run { continuation.resume(throwing: StreamError.closed) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    public func readSome(max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: StreamError.failed("receive failed: \(error)"))
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: StreamError.failed("send failed: \(error)"))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func close() {
        connection.cancel()
    }
}

/// Runs a closure at most once, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// Two connected in-memory streams, for tests and for joining layers in one process.
public final class MemoryStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming = Data()
    private var peerClosed = false
    private var selfClosed = false
    private var waiter: CheckedContinuation<Data, Error>?
    private var waiterMax = 0
    fileprivate weak var peer: MemoryStream?
    private var keepPeer: MemoryStream?

    public static func pair() -> (MemoryStream, MemoryStream) {
        let a = MemoryStream()
        let b = MemoryStream()
        a.peer = b
        b.peer = a
        a.keepPeer = b
        return (a, b)
    }

    public func readSome(max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !incoming.isEmpty {
                let out = Data(incoming.prefix(max))
                incoming = Data(incoming.dropFirst(out.count))
                lock.unlock()
                continuation.resume(returning: out)
            } else if peerClosed || selfClosed {
                lock.unlock()
                continuation.resume(returning: Data())
            } else {
                waiter = continuation
                waiterMax = max
                lock.unlock()
            }
        }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return selfClosed
    }

    public func write(_ data: Data) async throws {
        if isClosed { throw StreamError.closed }
        guard let peer else { throw StreamError.closed }
        peer.deliver(data)
    }

    public func close() {
        lock.lock()
        selfClosed = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(returning: Data())
        peer?.peerDidClose()
    }

    private func deliver(_ data: Data) {
        lock.lock()
        incoming.append(data)
        var out: Data?
        let pending = waiter
        if pending != nil {
            out = Data(incoming.prefix(waiterMax))
            incoming = Data(incoming.dropFirst(out!.count))
            waiter = nil
        }
        lock.unlock()
        if let pending, let out { pending.resume(returning: out) }
    }

    private func peerDidClose() {
        lock.lock()
        peerClosed = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(returning: Data())
    }
}
