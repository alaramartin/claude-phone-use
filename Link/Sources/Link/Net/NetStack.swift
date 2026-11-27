import Foundation

/// Runs a `TCPStack` and a `UDPStack` over a packet link: packets from the link go to `deliver(_:)`,
/// and the stacks' packets go to `transmit`, one at a time in order. TCP connections are `ByteStream`s
/// and UDP sockets are `UDPSocket`s.
public final class NetStack: @unchecked Sendable {
    public let stack: TCPStack
    public let udp: UDPStack
    private let lock = NSLock()
    private var waiters: [UUID: () -> Bool] = [:]
    private let outgoing: AsyncStream<Data>.Continuation
    private var tasks: [Task<Void, Never>] = []
    private let start = Date()
    private var stopped = false

    /// `transmit` sends one IPv6 packet over the link.
    public init(address: IPv6Address, mtu: Int, tickInterval: Double = 0.02, transmit: @escaping (Data) async throws -> Void) {
        stack = TCPStack(address: address, mtu: mtu)
        udp = UDPStack(address: address, mtu: mtu)
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        outgoing = continuation
        tasks.append(Task {
            for await packet in stream {
                do {
                    try await transmit(packet)
                } catch {
                    break
                }
            }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(tickInterval * 1_000_000_000))
                guard let self else { return }
                self.locked { self.stack.tick(now: self.now) }
            }
        })
    }

    public var now: Double { Date().timeIntervalSince(start) }

    public func deliver(_ packet: Data) {
        let nextHeaderIndex = packet.startIndex + 6
        if packet.count >= IPv6Packet.headerLength, packet[nextHeaderIndex] == IPv6Packet.udp,
           let parsed = IPv6Packet.parse(packet)
        {
            locked { udp.handle(parsed) }
            return
        }
        locked { stack.handle(packet: packet, now: now) }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for (_, check) in pending { _ = check() }
        outgoing.finish()
        for task in tasks { task.cancel() }
    }

    private func takeAllOutput() -> [Data] {
        stack.takeOutput() + udp.takeOutput()
    }

    /// Runs `body` on the stack, sends what it produced and wakes whoever can now go on.
    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        let result: T
        do {
            result = try body()
        } catch {
            let packets = takeAllOutput()
            lock.unlock()
            for packet in packets { outgoing.yield(packet) }
            throw error
        }
        var ready: [UUID] = []
        for (id, check) in waiters where check() { ready.append(id) }
        for id in ready { waiters.removeValue(forKey: id) }
        let packets = takeAllOutput()
        lock.unlock()
        for packet in packets { outgoing.yield(packet) }
        return result
    }

    /// Waits until `check` (run under the lock after every event) returns a value.
    func wait<T>(_ check: @escaping () -> Result<T, Error>?) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if stopped {
                lock.unlock()
                continuation.resume(throwing: TCPError.closed)
                return
            }
            if let result = check() {
                let packets = takeAllOutput()
                lock.unlock()
                for packet in packets { outgoing.yield(packet) }
                continuation.resume(with: result)
                return
            }
            let stoppedCheck = { [unowned self] in self.stopped }
            waiters[UUID()] = {
                if stoppedCheck() {
                    continuation.resume(throwing: TCPError.closed)
                    return true
                }
                guard let result = check() else { return false }
                continuation.resume(with: result)
                return true
            }
            lock.unlock()
        }
    }

    public func connect(to address: IPv6Address, port: UInt16, timeout: Double = 15) async throws -> TCPStream {
        let connection = try locked { try stack.connect(to: TCPEndpoint(address, port), now: now) }
        let deadline = now + timeout
        try await wait { [unowned self] () -> Result<Void, Error>? in
            if connection.isEstablished { return .success(()) }
            if let error = connection.error { return .failure(error) }
            if connection.state == .closed { return .failure(TCPError.closed) }
            if self.now > deadline {
                self.stack.abort(connection)
                return .failure(TCPError.timedOut)
            }
            return nil
        }
        return TCPStream(net: self, connection: connection)
    }

    /// A UDP socket that sends to and hears from `address` and `port` only. The stack picks the local
    /// port unless one is given.
    public func connectUDP(to address: IPv6Address, port: UInt16, localPort: UInt16? = nil) throws -> UDPSocket {
        let binding = try locked { try udp.bind(localPort: localPort, remoteAddress: address, remotePort: port) }
        return UDPSocket(net: self, binding: binding)
    }

    /// A UDP socket on `localPort` that hears from any remote. Use `receiveFrom()` and `send(_:to:port:)`.
    public func bindUDP(localPort: UInt16) throws -> UDPSocket {
        let binding = try locked { try udp.bind(localPort: localPort) }
        return UDPSocket(net: self, binding: binding)
    }

    public func listen(port: UInt16) {
        locked { stack.listen(port: port) }
    }

    public func accept(port: UInt16) async throws -> TCPStream {
        let connection = try await wait { [unowned self] () -> Result<TCPConnection, Error>? in
            self.stack.accept(port: port).map { .success($0) }
        }
        return TCPStream(net: self, connection: connection)
    }
}

/// A TCP connection inside the tunnel.
public final class TCPStream: ByteStream, @unchecked Sendable {
    public let connection: TCPConnection
    private let net: NetStack

    init(net: NetStack, connection: TCPConnection) {
        self.net = net
        self.connection = connection
    }

    public var local: TCPEndpoint { connection.local }
    public var remote: TCPEndpoint { connection.remote }

    public func readSome(max: Int) async throws -> Data {
        try await net.wait { [net, connection] () -> Result<Data, Error>? in
            if connection.readableCount > 0 {
                return .success(net.stack.read(connection, max: max, now: net.now))
            }
            if connection.peerClosed { return .success(Data()) }
            if let error = connection.error { return error == .closed ? .success(Data()) : .failure(error) }
            if connection.state == .closed { return .success(Data()) }
            return nil
        }
    }

    public func write(_ data: Data) async throws {
        var offset = 0
        while offset < data.count {
            let chunk = data.subdata(in: (data.startIndex + offset)..<data.endIndex)
            let written = try await net.wait { [net, connection] () -> Result<Int, Error>? in
                if let error = connection.error { return .failure(error) }
                if !connection.canWrite, connection.state != .synSent { return .failure(TCPError.closed) }
                if connection.sendSpace == 0 { return nil }
                return .success(net.stack.write(connection, chunk, now: net.now))
            }
            offset += written
        }
    }

    /// Waits until everything written has been acknowledged.
    public func drain(timeout: Double = 30) async throws {
        try await withTimeout(timeout, "draining \(connection.remote)") { [net, connection] in
            try await net.wait { () -> Result<Void, Error>? in
                if let error = connection.error { return .failure(error) }
                return connection.sendBuffer.isEmpty ? .success(()) : nil
            }
        }
    }

    public func close() {
        net.locked { net.stack.close(connection, now: net.now) }
    }

    public func abort() {
        net.locked { net.stack.abort(connection) }
    }
}
