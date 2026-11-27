import Foundation

/// What the device assigns for the tunnel: our address inside it, its own, and where RSD listens.
public struct TunnelParameters: CustomStringConvertible {
    public let clientAddress: IPv6Address
    public let netmask: String
    public let mtu: Int
    public let serverAddress: IPv6Address
    public let serverRSDPort: UInt16
    public let raw: PairValue

    public var description: String {
        "client \(clientAddress)/\(netmask) mtu \(mtu), server \(serverAddress), RSD port \(serverRSDPort)"
    }

    public init(_ raw: PairValue) throws {
        guard let client = raw.at("clientParameters", "address")?.string.flatMap(IPv6Address.init),
              let server = raw["serverAddress"]?.string.flatMap(IPv6Address.init)
        else { throw PairingError.unexpected("tunnel handshake response", raw) }
        self.raw = raw
        clientAddress = client
        serverAddress = server
        netmask = raw.at("clientParameters", "netmask")?.string ?? ""
        mtu = Int(raw.at("clientParameters", "mtu")?.integer ?? 1280)
        serverRSDPort = UInt16(clamping: raw["serverRSDPort"]?.integer ?? 0)
    }
}

/// The tunnel's opening exchange: `CDTunnel` (8 bytes), a big-endian UInt16 length, then JSON.
public enum CDTunnel {
    public static let magic = Data("CDTunnel".utf8)

    public static func frame(_ body: PairValue) throws -> Data {
        let json = try body.jsonData()
        var out = magic
        out.append(UInt8(json.count >> 8))
        out.append(UInt8(json.count & 0xFF))
        out.append(json)
        return out
    }

    public static func readFrame(_ reader: StreamReader) async throws -> PairValue {
        let header = try await reader.read(exactly: magic.count + 2)
        guard header.prefix(magic.count) == magic else { throw PairingError.badMagic(header.prefix(magic.count).hex) }
        let length = Int(header[header.startIndex + magic.count]) << 8 | Int(header[header.startIndex + magic.count + 1])
        return try PairValue.fromJSON(try await reader.read(exactly: length))
    }

    /// Sends the client handshake request and reads the device's answer.
    public static func handshake(_ stream: ByteStream, reader: StreamReader, mtu: Int = 16000) async throws -> TunnelParameters {
        try await stream.write(try frame(["type": "clientHandshakeRequest", "mtu": .int(Int64(mtu))]))
        return try TunnelParameters(try await readFrame(reader))
    }
}

/// An open tunnel: IPv6 packets back to back over the encrypted stream, and our TCP stack on top.
public final class Tunnel: @unchecked Sendable {
    public let parameters: TunnelParameters
    public let net: NetStack
    private let stream: ByteStream
    private var readTask: Task<Void, Never>?
    public private(set) var packetsIn = 0
    public var log: ((String) -> Void)?

    public init(stream: ByteStream, reader: StreamReader, parameters: TunnelParameters) {
        self.stream = stream
        self.parameters = parameters
        net = NetStack(address: parameters.clientAddress, mtu: parameters.mtu) { packet in
            try await stream.write(packet)
        }
        readTask = Task { [weak self] in
            await self?.readPackets(reader)
        }
    }

    /// Runs the tunnel handshake over an encrypted stream and starts carrying packets.
    public static func open(over stream: ByteStream, mtu: Int = 16000) async throws -> Tunnel {
        let reader = StreamReader(stream)
        let parameters = try await CDTunnel.handshake(stream, reader: reader, mtu: mtu)
        return Tunnel(stream: stream, reader: reader, parameters: parameters)
    }

    private func readPackets(_ reader: StreamReader) async {
        while !Task.isCancelled {
            do {
                let header = try await reader.read(exactly: IPv6Packet.headerLength)
                let total = IPv6Packet.length(ofPacketAt: header) ?? IPv6Packet.headerLength
                let body = try await reader.read(exactly: total - IPv6Packet.headerLength)
                packetsIn += 1
                net.deliver(header + body)
            } catch {
                log?("tunnel read ended: \(error)")
                net.stop()
                return
            }
        }
    }

    /// A TCP connection to a port on the device, through the tunnel.
    public func connect(port: UInt16, timeout: Double = 15) async throws -> TCPStream {
        try await net.connect(to: parameters.serverAddress, port: port, timeout: timeout)
    }

    public func connectRSD(timeout: Double = 15) async throws -> TCPStream {
        try await connect(port: parameters.serverRSDPort, timeout: timeout)
    }

    public func close() {
        readTask?.cancel()
        net.stop()
        stream.close()
    }
}

/// The whole route from a pair record to an open tunnel, over the device's remote pairing service.
public enum DeviceTunnel {
    public struct Opened {
        public let tunnel: Tunnel
        public let handshake: HandshakeReply
        public let session: VerifiedSession
        public let listenerPort: UInt16
        public let suite: TLSPSKStream.Suite
        public let control: ControlChannel
    }

    /// Handshake, pair-verify with `record`, ask for a TCP listener, TLS with the session's key,
    /// then the tunnel handshake.
    public static func open(host: String, port: UInt16, record: PairRecord, mtu: Int = 16000,
                            log: @escaping (String) -> Void = { _ in }) async throws -> Opened
    {
        let socket = try await SocketStream.connect(host: host, port: port)
        let control = ControlChannel(transport: FramedTransport(socket))
        let handshake = try await withTimeout(10, "handshake") { try await control.handshake() }
        log("handshake: device wire protocol \(handshake.wireProtocolVersion.map(String.init) ?? "?")")
        let session = try await withTimeout(15, "pair-verify") { try await PairVerify.run(control, record: record, log: log) }
        log("pair-verify done; device signature \(session.deviceSignatureValid.map { $0 ? "valid" : "INVALID" } ?? "unchecked")")
        let listener = try await withTimeout(10, "createListener") { try await control.createTCPListener(psk: session.sharedSecret) }
        log("tunnel listener on port \(listener.port): \(listener.raw)")
        let tunnelSocket = try await SocketStream.connect(host: host, port: listener.port)
        let tls = try await withTimeout(10, "TLS") { try await TLSPSKStream.connect(over: tunnelSocket, psk: session.sharedSecret) }
        log(String(format: "TLS up with suite 0x%04x", tls.suite.rawValue))
        let tunnel = try await withTimeout(10, "tunnel handshake") { try await Tunnel.open(over: tls, mtu: mtu) }
        log("tunnel: \(tunnel.parameters)")
        return Opened(tunnel: tunnel, handshake: handshake, session: session, listenerPort: listener.port, suite: tls.suite, control: control)
    }
}
