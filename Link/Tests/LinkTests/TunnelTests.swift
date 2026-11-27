import Foundation
import Testing
@testable import Link

@Suite struct TunnelTests {
    @Test func cdTunnelFrame() throws {
        let frame = try CDTunnel.frame(["type": "clientHandshakeRequest", "mtu": 16000])
        let json = #"{"mtu":16000,"type":"clientHandshakeRequest"}"#
        #expect(frame == Data("CDTunnel".utf8) + Data([0, UInt8(json.utf8.count)]) + Data(json.utf8))
    }

    @Test func parametersFromTheDeviceReply() throws {
        let reply = try PairValue.fromJSON(Data(#"{"clientParameters":{"address":"fdc4:4b1a:9f0e::2","mtu":16000,"netmask":"ffff:ffff:ffff:ffff::"},"serverAddress":"fdc4:4b1a:9f0e::1","serverRSDPort":61234,"type":"serverHandshakeResponse"}"#.utf8))
        let parameters = try TunnelParameters(reply)
        #expect(parameters.clientAddress == IPv6Address("fdc4:4b1a:9f0e::2"))
        #expect(parameters.serverAddress == IPv6Address("fdc4:4b1a:9f0e::1"))
        #expect(parameters.serverRSDPort == 61234)
        #expect(parameters.mtu == 16000)
    }

    /// A fake device end: answers the tunnel handshake, then runs its own stack on the packets with
    /// an echo service on the RSD port.
    @Test func echoThroughTheTunnel() async throws {
        let (hostEnd, deviceEnd) = MemoryStream.pair()
        let deviceAddress = IPv6Address("fd00:aaaa::1")!
        let rsdPort: UInt16 = 58783

        let device = Task { () -> NetStack in
            let reader = StreamReader(deviceEnd)
            let request = try await CDTunnel.readFrame(reader)
            #expect(request["type"] == "clientHandshakeRequest")
            try await deviceEnd.write(try CDTunnel.frame([
                "clientParameters": ["address": "fd00:aaaa::2", "mtu": 1500, "netmask": "ffff:ffff:ffff:ffff::"],
                "serverAddress": .string(deviceAddress.description),
                "serverRSDPort": .int(Int64(rsdPort)),
                "type": "serverHandshakeResponse",
            ]))
            let stack = NetStack(address: deviceAddress, mtu: 1500) { packet in try await deviceEnd.write(packet) }
            stack.listen(port: rsdPort)
            Task {
                while true {
                    guard let header = try? await reader.read(exactly: 40),
                          let body = try? await reader.read(exactly: IPv6Packet.length(ofPacketAt: header)! - 40)
                    else { return }
                    stack.deliver(header + body)
                }
            }
            Task {
                guard let connection = try? await stack.accept(port: rsdPort) else { return }
                while let chunk = try? await connection.readSome(max: 65536), !chunk.isEmpty {
                    try? await connection.write(chunk)
                }
                connection.close()
            }
            return stack
        }

        let tunnel = try await withTimeout(5, "tunnel open") { try await Tunnel.open(over: hostEnd, mtu: 1500) }
        let deviceStack = try await device.value
        defer { tunnel.close(); deviceStack.stop() }
        #expect(tunnel.parameters.serverRSDPort == rsdPort)

        let connection = try await tunnel.connectRSD(timeout: 5)
        let message = pattern(200_000, seed: 11)
        try await connection.write(message)
        connection.close()
        var echoed = Data()
        while true {
            let chunk = try await withTimeout(10, "echo") { try await connection.readSome(max: 65536) }
            if chunk.isEmpty { break }
            echoed.append(chunk)
        }
        #expect(echoed == message, "echoed \(echoed.count) of \(message.count) bytes")
        #expect(tunnel.packetsIn > 100)
    }
}
