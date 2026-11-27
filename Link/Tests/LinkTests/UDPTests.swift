import Foundation
import Testing
@testable import Link

@Suite struct UDPPacketTests {
    /// The captured packet with tcpdump's checksum written into the checksum field.
    func fixed(_ index: Int) throws -> IPv6Packet {
        var packet = try #require(IPv6Packet.parse(Data(hex: CapturedUDP.packets[index])!))
        let sum = CapturedUDP.checksums[index]
        packet.payload[packet.payload.startIndex + 6] = UInt8(sum >> 8)
        packet.payload[packet.payload.startIndex + 7] = UInt8(sum & 0xFF)
        return packet
    }

    @Test func checksumsMatchTcpdump() throws {
        #expect(CapturedUDP.packets.count == CapturedUDP.checksums.count)
        for index in CapturedUDP.packets.indices {
            let raw = try #require(IPv6Packet.parse(Data(hex: CapturedUDP.packets[index])!))
            #expect(raw.nextHeader == IPv6Packet.udp)
            #expect(throws: UDPError.badChecksum) { try UDPDatagram.parse(raw) }

            let packet = try fixed(index)
            let datagram = try UDPDatagram.parse(packet)
            #expect(datagram.checksum(source: packet.source, destination: packet.destination) == CapturedUDP.checksums[index])
            #expect(datagram.encoded(source: packet.source, destination: packet.destination) == packet.payload)
        }
    }

    @Test func capturedFields() throws {
        let first = try UDPDatagram.parse(fixed(0))
        #expect(first.sourcePort == 40001 && first.destinationPort == 40002 && first.payload.isEmpty)
        let text = try UDPDatagram.parse(fixed(2))
        #expect(String(decoding: text.payload, as: UTF8.self) == "hello from the udp capture")
        let large = try UDPDatagram.parse(fixed(3))
        #expect(large.payload == Data((0..<1024).map { UInt8($0 & 0xFF) }))
        let reply = try UDPDatagram.parse(fixed(5))
        #expect(reply.sourcePort == 40002 && reply.destinationPort == 40001)
        #expect(String(decoding: reply.payload, as: UTF8.self) == "reply")
        let odd = try UDPDatagram.parse(fixed(7))
        #expect(odd.payload == Data([0xFF, 0xFF, 0xFF]))
    }

    @Test func damagedDatagramsAreRejected() throws {
        var corrupted = try fixed(2)
        corrupted.payload[corrupted.payload.endIndex - 1] ^= 0x01
        #expect(throws: UDPError.badChecksum) { try UDPDatagram.parse(corrupted) }

        var zero = try fixed(2)
        zero.payload[zero.payload.startIndex + 6] = 0
        zero.payload[zero.payload.startIndex + 7] = 0
        #expect(throws: UDPError.zeroChecksum) { try UDPDatagram.parse(zero) }

        var long = try fixed(2)
        long.payload[long.payload.startIndex + 5] &+= 1
        #expect(throws: UDPError.badLength) { try UDPDatagram.parse(long) }

        var short = try fixed(2)
        short.payload[short.payload.startIndex + 4] = 0
        short.payload[short.payload.startIndex + 5] = 7
        #expect(throws: UDPError.badLength) { try UDPDatagram.parse(short) }

        var stub = try fixed(2)
        stub.payload = stub.payload.prefix(7)
        #expect(throws: UDPError.truncated) { try UDPDatagram.parse(stub) }
    }

    @Test func trailingBytesPastTheLengthAreIgnored() throws {
        var padded = try fixed(4)
        padded.payload.append(contentsOf: [1, 2, 3])
        #expect(try UDPDatagram.parse(padded) == UDPDatagram.parse(fixed(4)))
    }

    @Test func builtDatagramsMatchTheChecksumRule() throws {
        let source = IPv6Address("fd5c:37f2:8a::1")!
        let destination = IPv6Address("fd5c:37f2:8a::2")!
        for length in [0, 1, 2, 3, 172, 1400, 1401] {
            let datagram = UDPDatagram(sourcePort: 50000, destinationPort: 6000, payload: pattern(length, seed: UInt8(length & 0xFF)))
            let packet = try #require(IPv6Packet.parse(datagram.packet(source: source, destination: destination)))
            #expect(packet.nextHeader == 17)
            let words = Checksum.ones(source.bytes) &+ Checksum.ones(destination.bytes) &+ UInt32(packet.payload.count) &+ 17
            #expect(Checksum.fold(Checksum.ones(packet.payload, initial: words)) == 0)
            #expect(try UDPDatagram.parse(packet) == datagram)
        }
    }

    @Test func computedZeroIsSentAsAllOnes() throws {
        let source = IPv6Address("fd00::1")!
        let destination = IPv6Address("fd00::2")!
        var datagram = UDPDatagram(sourcePort: 1234, destinationPort: 5678, payload: Data("rtp!".utf8) + Data([0, 0]))
        let first = datagram.checksum(source: source, destination: destination)
        datagram.payload[datagram.payload.endIndex - 2] = UInt8(first >> 8)
        datagram.payload[datagram.payload.endIndex - 1] = UInt8(first & 0xFF)
        #expect(datagram.checksum(source: source, destination: destination) == 0xFFFF)
        let wire = datagram.encoded(source: source, destination: destination)
        #expect(wire[6] == 0xFF && wire[7] == 0xFF)
        let packet = IPv6Packet(source: source, destination: destination, nextHeader: IPv6Packet.udp, payload: wire)
        #expect(try UDPDatagram.parse(packet) == datagram)
    }
}

@Suite struct UDPStackTests {
    final class Box: @unchecked Sendable { var stack: NetStack? }

    /// Two async stacks joined in memory.
    func pair(mtu: Int = 1500) -> (NetStack, NetStack) {
        let toA = Box()
        let toB = Box()
        let a = NetStack(address: IPv6Address("fd00::1")!, mtu: mtu) { packet in toB.stack?.deliver(packet) }
        let b = NetStack(address: IPv6Address("fd00::2")!, mtu: mtu) { packet in toA.stack?.deliver(packet) }
        toA.stack = a
        toB.stack = b
        return (a, b)
    }

    func receive(_ socket: UDPSocket) async throws -> Data {
        try await withTimeout(5, "UDP receive") { try await socket.receive() }
    }

    @Test func connectedSocketsTalkBothWays() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let server = try b.connectUDP(to: a.stack.address, port: 40000, localPort: 6000)
        let client = try a.connectUDP(to: b.stack.address, port: 6000, localPort: 40000)
        let socket: ConnectedDatagramSocket = client
        try await socket.send(Data("ping".utf8))
        #expect(try await receive(server) == Data("ping".utf8))
        try await server.send(Data("pong".utf8))
        #expect(try await receive(client) == Data("pong".utf8))
        try await client.send(Data())
        #expect(try await receive(server) == Data())
    }

    @Test func stackPicksTheLocalPort() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let listener = try b.bindUDP(localPort: 7000)
        let client = try a.connectUDP(to: b.stack.address, port: 7000)
        #expect((49152...65000).contains(client.localPort))
        #expect(client.remoteAddress == b.stack.address && client.remotePort == 7000)
        try await client.send(Data("hello".utf8))
        let (data, address, port) = try await withTimeout(5, "receiveFrom") { try await listener.receiveFrom() }
        #expect(data == Data("hello".utf8) && address == a.stack.address && port == client.localPort)
        try await listener.send(Data("back".utf8), to: address, port: port)
        #expect(try await receive(client) == Data("back".utf8))
    }

    @Test func boundSocketHearsFromAnyRemote() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let announced = try a.bindUDP(localPort: 51000)
        let first = try b.connectUDP(to: a.stack.address, port: 51000)
        let second = try b.connectUDP(to: a.stack.address, port: 51000)
        try await first.send(Data("one".utf8))
        try await second.send(Data("two".utf8))
        let one = try await withTimeout(5, "first") { try await announced.receiveFrom() }
        let two = try await withTimeout(5, "second") { try await announced.receiveFrom() }
        #expect(one.0 == Data("one".utf8) && one.2 == first.localPort)
        #expect(two.0 == Data("two".utf8) && two.2 == second.localPort)
        await #expect(throws: UDPError.notConnected) { try await announced.send(Data("x".utf8)) }
    }

    @Test func connectedSocketIgnoresOtherRemotes() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let connected = try a.connectUDP(to: b.stack.address, port: 6000, localPort: 52000)
        let stranger = try b.connectUDP(to: a.stack.address, port: 52000, localPort: 6001)
        let peer = try b.connectUDP(to: a.stack.address, port: 52000, localPort: 6000)
        try await stranger.send(Data("not for you".utf8))
        try await peer.send(Data("for you".utf8))
        #expect(try await receive(connected) == Data("for you".utf8))
        #expect(a.udp.dropped == 1)
    }

    @Test func datagramsToClosedPortsAreDropped() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let client = try a.connectUDP(to: b.stack.address, port: 9)
        try await client.send(Data("nobody".utf8))
        let probe = try b.bindUDP(localPort: 10)
        try await client.send(Data("still nobody".utf8), to: b.stack.address, port: 10)
        #expect(try await receive(probe) == Data("still nobody".utf8))
        #expect(b.udp.dropped == 1)
    }

    @Test func manyDatagramsArriveInOrder() async throws {
        let (a, b) = pair(mtu: 16000)
        defer { a.stop(); b.stop() }
        let receiver = try b.bindUDP(localPort: 5004)
        let sender = try a.connectUDP(to: b.stack.address, port: 5004)
        let sizes = (0..<2000).map { ($0 * 7919) % 15952 }
        let reader = Task { () -> [Data] in
            var got: [Data] = []
            while got.count < sizes.count { got.append(try await receiver.receive()) }
            return got
        }
        for (index, size) in sizes.enumerated() {
            try await sender.send(pattern(size, seed: UInt8(index & 0xFF)))
        }
        let got = try await withTimeout(20, "2000 datagrams") { try await reader.value }
        let expected = sizes.enumerated().map { pattern($0.element, seed: UInt8($0.offset & 0xFF)) }
        #expect(got.count == expected.count)
        #expect(got == expected, "\(zip(got, expected).filter { $0 != $1 }.count) datagrams differ")
    }

    @Test func limits() async throws {
        let (a, b) = pair(mtu: 1500)
        defer { a.stop(); b.stop() }
        _ = try a.bindUDP(localPort: 5000)
        #expect(throws: UDPError.portInUse(5000)) { _ = try a.bindUDP(localPort: 5000) }
        #expect(throws: UDPError.portInUse(5000)) { _ = try a.connectUDP(to: b.stack.address, port: 1, localPort: 5000) }
        let socket = try a.connectUDP(to: b.stack.address, port: 5000)
        try await socket.send(Data(count: 1452))
        await #expect(throws: UDPError.tooLarge(1453, max: 1452)) { try await socket.send(Data(count: 1453)) }
    }

    @Test func closeWakesAWaitingReceive() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        let socket = try a.bindUDP(localPort: 5001)
        let waiting = Task { try await socket.receive() }
        try await Task.sleep(nanoseconds: 50_000_000)
        socket.close()
        await #expect(throws: UDPError.closed) { _ = try await withTimeout(5, "closed receive") { try await waiting.value } }
        await #expect(throws: UDPError.closed) { try await socket.send(Data(), to: b.stack.address, port: 1) }
        _ = try a.bindUDP(localPort: 5001)
    }

    @Test func stopWakesAWaitingReceive() async throws {
        let (a, b) = pair()
        defer { b.stop() }
        let socket = try a.bindUDP(localPort: 5002)
        let waiting = Task { try await socket.receive() }
        try await Task.sleep(nanoseconds: 50_000_000)
        a.stop()
        await #expect(throws: UDPError.closed) { _ = try await withTimeout(5, "stopped receive") { try await waiting.value } }
    }

    @Test func udpAndTcpShareTheStacks() async throws {
        let (a, b) = pair()
        defer { a.stop(); b.stop() }
        b.listen(port: 7)
        let server = Task {
            let connection = try await b.accept(port: 7)
            var total = 0
            while true {
                let chunk = try await connection.readSome(max: 65536)
                if chunk.isEmpty { break }
                total += chunk.count
            }
            return total
        }
        let video = try b.bindUDP(localPort: 7)
        let tcp = try await a.connect(to: b.stack.address, port: 7)
        let udp = try a.connectUDP(to: b.stack.address, port: 7)
        let bytes = pattern(300_000, seed: 3)
        let writer = Task { try await tcp.write(bytes); tcp.close() }
        for index in 0..<50 { try await udp.send(Data([UInt8(index)])) }
        var heard: [UInt8] = []
        while heard.count < 50 { heard.append(contentsOf: try await receive(video)) }
        try await writer.value
        #expect(try await withTimeout(10, "tcp total") { try await server.value } == bytes.count)
        #expect(heard == (0..<50).map { UInt8($0) })
    }
}
