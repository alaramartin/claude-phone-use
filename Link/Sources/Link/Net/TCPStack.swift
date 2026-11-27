import Foundation

/// A userspace TCP over IPv6, with no I/O of its own: packets go in through `handle(packet:now:)`,
/// come out of `takeOutput()`, and `tick(now:)` runs the timers.
public final class TCPStack {
    public struct Key: Hashable {
        public let localPort: UInt16
        public let remote: TCPEndpoint
    }

    public let address: IPv6Address
    public let mtu: Int
    public var receiveCapacity = 65535
    public var sendCapacity = 1 << 20
    public private(set) var connections: [Key: TCPConnection] = [:]
    private var listening: Set<UInt16> = []
    private var acceptQueues: [UInt16: [TCPConnection]] = [:]
    private var outbox: [Data] = []
    private var nextPort: UInt16
    public private(set) var dropped = 0
    public var log: ((String) -> Void)?

    public init(address: IPv6Address, mtu: Int) {
        self.address = address
        self.mtu = mtu
        nextPort = UInt16.random(in: 49152...65000)
    }

    public var mss: Int { max(536, mtu - IPv6Packet.headerLength - 20) }

    // MARK: App side

    public func connect(to remote: TCPEndpoint, now: Double) throws -> TCPConnection {
        var port: UInt16?
        for _ in 0..<16384 {
            nextPort = nextPort >= 65000 ? 49152 : nextPort + 1
            if connections[Key(localPort: nextPort, remote: remote)] == nil, !listening.contains(nextPort) {
                port = nextPort
                break
            }
        }
        guard let port else { throw TCPError.noRoute }
        let connection = TCPConnection(
            local: TCPEndpoint(address, port), remote: remote, mss: mss, receiveCapacity: receiveCapacity,
            sendCapacity: sendCapacity, state: .synSent, iss: UInt32.random(in: 0...UInt32.max))
        connections[Key(localPort: port, remote: remote)] = connection
        emit(connection, connection.startConnect(now: now))
        return connection
    }

    public func listen(port: UInt16) {
        listening.insert(port)
        acceptQueues[port, default: []] = acceptQueues[port, default: []]
    }

    /// An established connection waiting on a listening port.
    public func accept(port: UInt16) -> TCPConnection? {
        guard var queue = acceptQueues[port], let index = queue.firstIndex(where: { $0.state != .synReceived }) else { return nil }
        let connection = queue.remove(at: index)
        acceptQueues[port] = queue
        return connection
    }

    public func read(_ connection: TCPConnection, max: Int, now: Double) -> Data {
        let data = connection.read(max: max)
        flush(connection, now: now)
        return data
    }

    public func write(_ connection: TCPConnection, _ data: Data, now: Double) -> Int {
        let count = connection.write(data)
        flush(connection, now: now)
        return count
    }

    public func close(_ connection: TCPConnection, now: Double) {
        connection.close()
        flush(connection, now: now)
    }

    public func abort(_ connection: TCPConnection) {
        if let reset = connection.abort() { emit(connection, [reset]) }
        connections.removeValue(forKey: Key(localPort: connection.local.port, remote: connection.remote))
    }

    public func flush(_ connection: TCPConnection, now: Double) {
        emit(connection, connection.output(now: now))
    }

    // MARK: Network side

    public func handle(packet data: Data, now: Double) {
        guard let packet = IPv6Packet.parse(data) else {
            dropped += 1
            log?("dropped: not an IPv6 packet (\(data.count) bytes)")
            return
        }
        guard packet.destination == address else {
            dropped += 1
            log?("dropped: for \(packet.destination), not \(address)")
            return
        }
        guard packet.nextHeader == IPv6Packet.tcp else {
            dropped += 1
            log?("dropped: next header \(packet.nextHeader)")
            return
        }
        let segment: TCPSegment
        do {
            segment = try TCPSegment.parse(packet)
        } catch {
            dropped += 1
            log?("dropped: \(error)")
            return
        }
        let remote = TCPEndpoint(packet.source, segment.sourcePort)
        let key = Key(localPort: segment.destinationPort, remote: remote)
        if let connection = connections[key] {
            emit(connection, connection.handle(segment, now: now))
            return
        }
        if listening.contains(segment.destinationPort), segment.flags == [.syn] {
            let connection = TCPConnection(
                local: TCPEndpoint(address, segment.destinationPort), remote: remote, mss: mss,
                receiveCapacity: receiveCapacity, sendCapacity: sendCapacity, state: .listen,
                iss: UInt32.random(in: 0...UInt32.max))
            connections[key] = connection
            acceptQueues[segment.destinationPort, default: []].append(connection)
            emit(connection, connection.acceptSyn(segment, now: now))
            return
        }
        if segment.flags.contains(.rst) { return }
        let reset: TCPSegment
        if segment.flags.contains(.ack) {
            reset = TCPSegment(sourcePort: segment.destinationPort, destinationPort: segment.sourcePort,
                               sequence: segment.acknowledgment, acknowledgment: 0, flags: [.rst], window: 0)
        } else {
            reset = TCPSegment(sourcePort: segment.destinationPort, destinationPort: segment.sourcePort, sequence: 0,
                               acknowledgment: segment.sequence &+ segment.length, flags: [.rst, .ack], window: 0)
        }
        outbox.append(reset.packet(source: address, destination: packet.source))
    }

    public func tick(now: Double) {
        for (key, connection) in connections {
            emit(connection, connection.timer(now: now))
            if connection.state == .closed {
                connections.removeValue(forKey: key)
            }
        }
    }

    public var nextDeadline: Double? {
        connections.values.compactMap { $0.nextDeadline }.min()
    }

    public func takeOutput() -> [Data] {
        defer { outbox.removeAll() }
        return outbox
    }

    private func emit(_ connection: TCPConnection, _ segments: [TCPSegment]) {
        for segment in segments {
            log?("send \(connection.remote) \(segment)")
            outbox.append(segment.packet(source: address, destination: connection.remote.address))
        }
    }
}
