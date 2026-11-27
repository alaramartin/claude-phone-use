import Foundation

public enum UDPError: Error, CustomStringConvertible, Equatable {
    case truncated
    case badLength
    case badChecksum
    case zeroChecksum
    case tooLarge(Int, max: Int)
    case portInUse(UInt16)
    case noFreePort
    case notConnected
    case closed

    public var description: String {
        switch self {
        case .truncated: return "UDP datagram shorter than its header"
        case .badLength: return "UDP length field does not fit the packet"
        case .badChecksum: return "UDP checksum does not match"
        case .zeroChecksum: return "UDP checksum is zero, which IPv6 does not allow"
        case .tooLarge(let size, let max): return "UDP payload of \(size) bytes is over the \(max) that fit in one packet"
        case .portInUse(let port): return "UDP port \(port) is already bound"
        case .noFreePort: return "no free UDP port"
        case .notConnected: return "the UDP socket has no remote to send to"
        case .closed: return "the UDP socket is closed"
        }
    }
}

/// A UDP datagram (RFC 768) carried in IPv6, with the checksum RFC 8200 section 8.1 requires.
public struct UDPDatagram: Equatable {
    public static let headerLength = 8

    public var sourcePort: UInt16
    public var destinationPort: UInt16
    public var payload: Data

    public init(sourcePort: UInt16, destinationPort: UInt16, payload: Data) {
        self.sourcePort = sourcePort
        self.destinationPort = destinationPort
        self.payload = payload
    }

    /// Parses the datagram in `packet` and checks its length and checksum.
    public static func parse(_ packet: IPv6Packet) throws -> UDPDatagram {
        let bytes = [UInt8](packet.payload)
        guard bytes.count >= headerLength else { throw UDPError.truncated }
        let length = Int(bytes[4]) << 8 | Int(bytes[5])
        guard length >= headerLength, length <= bytes.count else { throw UDPError.badLength }
        let checksum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        guard checksum != 0 else { throw UDPError.zeroChecksum }
        let datagram = Data(bytes[0..<length])
        var sum = Checksum.ones(packet.source.bytes)
        sum = Checksum.ones(packet.destination.bytes, initial: sum)
        sum &+= UInt32(length) &+ UInt32(IPv6Packet.udp)
        guard Checksum.fold(Checksum.ones(datagram, initial: sum)) == 0 else { throw UDPError.badChecksum }
        return UDPDatagram(
            sourcePort: UInt16(bytes[0]) << 8 | UInt16(bytes[1]),
            destinationPort: UInt16(bytes[2]) << 8 | UInt16(bytes[3]),
            payload: Data(bytes[headerLength..<length]))
    }

    /// The checksum for this datagram between `source` and `destination`. A computed zero is sent as 0xFFFF.
    public func checksum(source: IPv6Address, destination: IPv6Address) -> UInt16 {
        let value = Checksum.upperLayer(source: source, destination: destination, nextHeader: IPv6Packet.udp,
                                        payload: header(checksum: 0) + payload)
        return value == 0 ? 0xFFFF : value
    }

    public func encoded(source: IPv6Address, destination: IPv6Address) -> Data {
        header(checksum: checksum(source: source, destination: destination)) + payload
    }

    public func packet(source: IPv6Address, destination: IPv6Address, hopLimit: UInt8 = 64) -> Data {
        IPv6Packet(source: source, destination: destination, nextHeader: IPv6Packet.udp, hopLimit: hopLimit,
                   payload: encoded(source: source, destination: destination)).encoded()
    }

    private func header(checksum: UInt16) -> Data {
        let length = UDPDatagram.headerLength + payload.count
        return Data([
            UInt8(sourcePort >> 8), UInt8(sourcePort & 0xFF),
            UInt8(destinationPort >> 8), UInt8(destinationPort & 0xFF),
            UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF),
            UInt8(checksum >> 8), UInt8(checksum & 0xFF),
        ])
    }
}

/// UDP over IPv6 with no I/O of its own: packets go in through `handle(_:)` and come out of `takeOutput()`.
public final class UDPStack {
    public struct Received: Equatable {
        public let payload: Data
        public let address: IPv6Address
        public let port: UInt16
    }

    /// One bound local port. With a remote set, only datagrams from that remote are kept.
    public final class Binding {
        public let localPort: UInt16
        public let remoteAddress: IPv6Address?
        public let remotePort: UInt16?
        public fileprivate(set) var queue: [Received] = []
        public fileprivate(set) var isClosed = false
        public fileprivate(set) var dropped = 0

        init(localPort: UInt16, remoteAddress: IPv6Address?, remotePort: UInt16?) {
            self.localPort = localPort
            self.remoteAddress = remoteAddress
            self.remotePort = remotePort
        }
    }

    public let address: IPv6Address
    public let mtu: Int
    public var queueLimit = 8192
    public private(set) var bindings: [UInt16: Binding] = [:]
    public private(set) var dropped = 0
    public var log: ((String) -> Void)?
    private var outbox: [Data] = []
    private var nextPort: UInt16

    public init(address: IPv6Address, mtu: Int) {
        self.address = address
        self.mtu = mtu
        nextPort = UInt16.random(in: 49152...65000)
    }

    public var maxPayload: Int { mtu - IPv6Packet.headerLength - UDPDatagram.headerLength }

    public func bind(localPort: UInt16? = nil, remoteAddress: IPv6Address? = nil, remotePort: UInt16? = nil) throws -> Binding {
        let port: UInt16
        if let localPort, localPort != 0 {
            guard bindings[localPort] == nil else { throw UDPError.portInUse(localPort) }
            port = localPort
        } else {
            var free: UInt16?
            for _ in 0..<16384 {
                nextPort = nextPort >= 65000 ? 49152 : nextPort + 1
                if bindings[nextPort] == nil {
                    free = nextPort
                    break
                }
            }
            guard let free else { throw UDPError.noFreePort }
            port = free
        }
        let binding = Binding(localPort: port, remoteAddress: remoteAddress, remotePort: remotePort)
        bindings[port] = binding
        return binding
    }

    public func send(_ binding: Binding, _ payload: Data, to address: IPv6Address, port: UInt16) throws {
        guard !binding.isClosed else { throw UDPError.closed }
        guard payload.count <= maxPayload else { throw UDPError.tooLarge(payload.count, max: maxPayload) }
        let datagram = UDPDatagram(sourcePort: binding.localPort, destinationPort: port, payload: payload)
        outbox.append(datagram.packet(source: self.address, destination: address))
    }

    public func receive(_ binding: Binding) -> Received? {
        guard !binding.queue.isEmpty else { return nil }
        return binding.queue.removeFirst()
    }

    public func close(_ binding: Binding) {
        binding.isClosed = true
        binding.queue.removeAll()
        if bindings[binding.localPort] === binding {
            bindings.removeValue(forKey: binding.localPort)
        }
    }

    public func handle(_ packet: IPv6Packet) {
        guard packet.destination == address else {
            drop("for \(packet.destination), not \(address)")
            return
        }
        let datagram: UDPDatagram
        do {
            datagram = try UDPDatagram.parse(packet)
        } catch {
            drop("\(error)")
            return
        }
        guard let binding = bindings[datagram.destinationPort] else {
            drop("no socket on UDP port \(datagram.destinationPort)")
            return
        }
        if let remoteAddress = binding.remoteAddress, let remotePort = binding.remotePort,
           remoteAddress != packet.source || remotePort != datagram.sourcePort
        {
            drop("UDP port \(binding.localPort) is connected to [\(remoteAddress)]:\(remotePort), not [\(packet.source)]:\(datagram.sourcePort)")
            return
        }
        guard binding.queue.count < queueLimit else {
            binding.dropped += 1
            drop("UDP port \(binding.localPort) queue is full")
            return
        }
        binding.queue.append(Received(payload: datagram.payload, address: packet.source, port: datagram.sourcePort))
    }

    public func takeOutput() -> [Data] {
        defer { outbox.removeAll() }
        return outbox
    }

    private func drop(_ why: String) {
        dropped += 1
        log?("dropped: \(why)")
    }
}

/// A datagram socket connected to one remote address and port.
public protocol ConnectedDatagramSocket: AnyObject {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

/// A UDP socket inside the tunnel. Made with `NetStack.connectUDP` it sends to and hears from one
/// remote; made with `NetStack.bindUDP` it hears from anyone and sends with `send(_:to:port:)`.
public final class UDPSocket: ConnectedDatagramSocket, @unchecked Sendable {
    public let binding: UDPStack.Binding
    private let net: NetStack

    init(net: NetStack, binding: UDPStack.Binding) {
        self.net = net
        self.binding = binding
    }

    public var localAddress: IPv6Address { net.udp.address }
    public var localPort: UInt16 { binding.localPort }
    public var remoteAddress: IPv6Address? { binding.remoteAddress }
    public var remotePort: UInt16? { binding.remotePort }

    public func send(_ data: Data) async throws {
        guard let address = binding.remoteAddress, let port = binding.remotePort else { throw UDPError.notConnected }
        try await send(data, to: address, port: port)
    }

    public func send(_ data: Data, to address: IPv6Address, port: UInt16) async throws {
        try net.locked { try net.udp.send(binding, data, to: address, port: port) }
    }

    public func receive() async throws -> Data {
        try await receiveFrom().0
    }

    public func receiveFrom() async throws -> (Data, IPv6Address, UInt16) {
        do {
            let received = try await net.wait { [net, binding] () -> Result<UDPStack.Received, Error>? in
                if binding.isClosed { return .failure(UDPError.closed) }
                return net.udp.receive(binding).map { .success($0) }
            }
            return (received.payload, received.address, received.port)
        } catch TCPError.closed {
            throw UDPError.closed
        }
    }

    public func close() {
        net.locked { net.udp.close(binding) }
    }
}
