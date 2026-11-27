import Foundation
import Testing
@testable import Link

@Suite struct PacketTests {
    @Test func addresses() {
        #expect(IPv6Address("fd5c:37f2:8a::1")?.description == "fd5c:37f2:8a::1")
        #expect(IPv6Address("::1")?.bytes == Data(count: 15) + Data([1]))
        #expect(IPv6Address("fe80::1%en0")?.description == "fe80::1")
        #expect(IPv6Address("10.0.0.1") == nil)
    }

    @Test func capturedPacketsCheckAndReencode() throws {
        #expect(CapturedPackets.packets.count == 12)
        for hex in CapturedPackets.packets {
            let raw = Data(hex: hex)!
            let packet = try #require(IPv6Packet.parse(raw))
            #expect(packet.encoded() == raw)
            let segment = try TCPSegment.parse(packet)
            #expect(segment.encoded(source: packet.source, destination: packet.destination) == packet.payload)
        }
        let syn = try TCPSegment.parse(IPv6Packet.parse(Data(hex: CapturedPackets.packets[0])!)!)
        #expect(syn.flags == [.syn])
        #expect(syn.mss == 16324)
        #expect(syn.destinationPort == 47200)
        let data = try TCPSegment.parse(IPv6Packet.parse(Data(hex: CapturedPackets.packets[4])!)!)
        #expect(String(decoding: data.payload, as: UTF8.self) == "hello from the checksum capture")
    }

    @Test func corruptedPacketIsRejected() throws {
        var raw = Data(hex: CapturedPackets.packets[4])!
        raw[raw.count - 1] ^= 0x01
        let packet = try #require(IPv6Packet.parse(raw))
        #expect(throws: TCPSegment.ParseError.self) { try TCPSegment.parse(packet) }
    }

    @Test func builtSegmentsMatchTheChecksumRule() throws {
        let source = IPv6Address("fd00::1")!
        let destination = IPv6Address("fd00::2")!
        for length in [0, 1, 2, 3, 1000, 1001] {
            let segment = TCPSegment(sourcePort: 50000, destinationPort: 58783, sequence: 0xFFFF_FFF0, acknowledgment: 7,
                                     flags: [.ack, .psh], window: 65535, mss: length == 0 ? 1440 : nil,
                                     payload: Data((0..<length).map { UInt8($0 & 0xFF) }))
            let wire = segment.packet(source: source, destination: destination)
            let packet = try #require(IPv6Packet.parse(wire))
            let words = Checksum.ones(source.bytes) &+ Checksum.ones(destination.bytes) &+ UInt32(packet.payload.count) &+ 6
            #expect(Checksum.fold(Checksum.ones(packet.payload, initial: words)) == 0)
            #expect(try TCPSegment.parse(packet) == {
                var expected = segment
                expected.options = length == 0 ? Data([2, 4, 0x05, 0xA0]) : Data()
                return expected
            }())
        }
    }

    @Test func packetLengthFromHeader() {
        let packet = IPv6Packet(source: IPv6Address("::1")!, destination: IPv6Address("::2")!, nextHeader: 6, payload: Data(count: 77))
        #expect(IPv6Packet.length(ofPacketAt: packet.encoded()) == 117)
        #expect(IPv6Packet.length(ofPacketAt: Data(count: 10)) == nil)
    }
}

/// Two stacks joined by a simulated link with virtual time.
final class SimulatedLink {
    struct InFlight {
        let at: Double
        let order: Int
        let toB: Bool
        let packet: Data
    }

    let a: TCPStack
    let b: TCPStack
    var now = 0.0
    var latency = 0.005
    var jitter = 0.0
    var loss = 0.0
    var duplicate = 0.0
    var dropEverything = false
    var maxSegment = 0
    private var queue: [InFlight] = []
    private var counter = 0
    private var random = SplitMix64(seed: 42)
    private(set) var delivered = 0
    private(set) var lost = 0

    init(mtu: Int = 1500, seed: UInt64 = 42) {
        a = TCPStack(address: IPv6Address("fd00::1")!, mtu: mtu)
        b = TCPStack(address: IPv6Address("fd00::2")!, mtu: mtu)
        random = SplitMix64(seed: seed)
    }

    private func collect() {
        for (stack, toB) in [(a, true), (b, false)] {
            for packet in stack.takeOutput() {
                maxSegment = max(maxSegment, packet.count - 40)
                if dropEverything || random.unit() < loss {
                    lost += 1
                    continue
                }
                let copies = random.unit() < duplicate ? 2 : 1
                for _ in 0..<copies {
                    counter += 1
                    queue.append(InFlight(at: now + latency + random.unit() * jitter, order: counter, toB: toB, packet: packet))
                }
            }
        }
    }

    /// Runs until `done` holds, calling `step` after every event so the test can act like an app.
    func run(maxTime: Double = 600, step: () -> Void = {}, until done: () -> Bool) -> Bool {
        while now < maxTime {
            step()
            collect()
            if done() { return true }
            let nextPacket = queue.map(\.at).min()
            let nextTimer = [a.nextDeadline, b.nextDeadline].compactMap { $0 }.min()
            let next = [nextPacket, nextTimer, now + 0.05].compactMap { $0 }.min()!
            now = max(now, next)
            queue.sort { ($0.at, $0.order) < ($1.at, $1.order) }
            while let first = queue.first, first.at <= now {
                queue.removeFirst()
                delivered += 1
                (first.toB ? b : a).handle(packet: first.packet, now: now)
            }
            a.tick(now: now)
            b.tick(now: now)
        }
        return done()
    }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

func pattern(_ count: Int, seed: UInt8) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed) &+ $0 >> 8) })
}

/// Moves `outgoing` from `sender` to `receiver` and collects what arrives.
final class Transfer {
    let link: SimulatedLink
    let senderStack: TCPStack
    let sender: TCPConnection
    let receiverStack: TCPStack
    let receiver: TCPConnection
    let outgoing: Data
    var sent = 0
    var received = Data()
    var closeWhenDone = true
    var readsPaused = false

    init(link: SimulatedLink, from senderStack: TCPStack, _ sender: TCPConnection, to receiverStack: TCPStack, _ receiver: TCPConnection, data: Data) {
        self.link = link
        self.senderStack = senderStack
        self.sender = sender
        self.receiverStack = receiverStack
        self.receiver = receiver
        self.outgoing = data
    }

    func step() {
        if sent < outgoing.count {
            sent += senderStack.write(sender, outgoing.subdata(in: sent..<min(outgoing.count, sent + 100_000)), now: link.now)
            if sent == outgoing.count, closeWhenDone { senderStack.close(sender, now: link.now) }
        }
        if !readsPaused {
            while receiver.readableCount > 0 { received.append(receiverStack.read(receiver, max: 70000, now: link.now)) }
        }
    }

    var done: Bool { received.count == outgoing.count && (!closeWhenDone || receiver.peerClosed) }
    var matches: Bool { received == outgoing }
}

@Suite struct TCPTests {
    func open(_ link: SimulatedLink, port: UInt16 = 58783) throws -> (TCPConnection, TCPConnection) {
        link.b.listen(port: port)
        let client = try link.a.connect(to: TCPEndpoint(link.b.address, port), now: link.now)
        var server: TCPConnection?
        let ok = link.run(step: { if server == nil { server = link.b.accept(port: port) } }) {
            client.isEstablished && server != nil
        }
        #expect(ok, "handshake did not finish")
        return (client, try #require(server))
    }

    @Test func handshakeAndSmallExchange() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        #expect(client.state == .established && server.state == .established)
        _ = link.a.write(client, Data("ping".utf8), now: link.now)
        var got = Data()
        _ = link.run(step: { got.append(link.b.read(server, max: 100, now: link.now)) }) { got.count == 4 }
        #expect(got == Data("ping".utf8))
        _ = link.b.write(server, Data("pong".utf8), now: link.now)
        var back = Data()
        _ = link.run(step: { back.append(link.a.read(client, max: 100, now: link.now)) }) { back.count == 4 }
        #expect(back == Data("pong".utf8))
    }

    @Test func orderlyCloseFromBothSides() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        link.a.close(client, now: link.now)
        #expect(link.run { server.peerClosed && client.state == .finWait2 })
        #expect(server.state == .closeWait)
        link.b.close(server, now: link.now)
        #expect(link.run { server.state == .closed && client.state == .timeWait })
        #expect(link.run { client.state == .closed })
        #expect(link.a.connections.isEmpty && link.b.connections.isEmpty)
    }

    @Test func simultaneousClose() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        link.a.close(client, now: link.now)
        link.b.close(server, now: link.now)
        #expect(link.run { client.state == .closed && server.state == .closed })
    }

    @Test func bulkTransferCleanLink() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        let transfer = Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(2_000_000, seed: 1))
        #expect(link.run(step: transfer.step) { transfer.done })
        #expect(transfer.matches, "received \(transfer.received.count) of \(transfer.outgoing.count) bytes")
        #expect(link.maxSegment <= 1500 - 40)
    }

    @Test(arguments: [(0.05, 0.0, 0.0, UInt64(1)), (0.0, 0.02, 0.0, 2), (0.0, 0.0, 0.1, 3), (0.08, 0.03, 0.05, 4), (0.2, 0.01, 0.02, 5)])
    func bulkTransferBadLink(loss: Double, jitter: Double, duplicate: Double, seed: UInt64) throws {
        let link = SimulatedLink(seed: seed)
        link.loss = loss
        link.jitter = jitter
        link.duplicate = duplicate
        let (client, server) = try open(link)
        let up = Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(400_000, seed: 2))
        let down = Transfer(link: link, from: link.b, server, to: link.a, client, data: pattern(300_000, seed: 3))
        let finished = link.run(maxTime: 3000, step: { up.step(); down.step() }) { up.done && down.done }
        #expect(finished, "transfer stalled: up \(up.received.count)/\(up.outgoing.count) down \(down.received.count)/\(down.outgoing.count) at t=\(link.now); client \(client.summary); server \(server.summary)")
        #expect(up.matches, "received \(up.received.count) of \(up.outgoing.count) bytes")
        #expect(down.matches, "received \(down.received.count) of \(down.outgoing.count) bytes")
        #expect(link.run(maxTime: link.now + 200) { client.state == .closed && server.state == .closed })
    }

    @Test func severalConnectionsAtOnce() throws {
        let link = SimulatedLink()
        link.loss = 0.03
        link.jitter = 0.01
        link.b.listen(port: 1000)
        link.b.listen(port: 2000)
        let clients = try [1000, 1000, 2000, 2000, 1000].map { try link.a.connect(to: TCPEndpoint(link.b.address, UInt16($0)), now: 0) }
        var servers: [TCPConnection] = []
        #expect(link.run(step: {
            while let s = link.b.accept(port: 1000) { servers.append(s) }
            while let s = link.b.accept(port: 2000) { servers.append(s) }
        }) { servers.count == 5 && clients.allSatisfy(\.isEstablished) })
        #expect(Set(clients.map(\.local.port)).count == 5)
        var transfers: [Transfer] = []
        for (index, client) in clients.enumerated() {
            let server = try #require(servers.first { $0.remote.port == client.local.port })
            transfers.append(Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(100_000 + index * 7777, seed: UInt8(index))))
        }
        #expect(link.run(step: { transfers.forEach { $0.step() } }) { transfers.allSatisfy(\.done) })
        for transfer in transfers { #expect(transfer.matches, "received \(transfer.received.count) of \(transfer.outgoing.count) bytes") }
    }

    @Test func zeroWindowThenResume() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        let transfer = Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(300_000, seed: 9))
        transfer.readsPaused = true
        _ = link.run(maxTime: 20, step: transfer.step) { false }
        #expect(server.readableCount == 65535)
        #expect(client.sndWnd == 0)
        transfer.readsPaused = false
        #expect(link.run(step: transfer.step) { transfer.done })
        #expect(transfer.matches, "received \(transfer.received.count) of \(transfer.outgoing.count) bytes")
    }

    @Test func zeroWindowUpdateLostStillRecovers() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        let transfer = Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(200_000, seed: 4))
        transfer.readsPaused = true
        _ = link.run(maxTime: 10, step: transfer.step) { false }
        link.dropEverything = true
        transfer.readsPaused = false
        _ = link.run(maxTime: link.now + 0.1, step: transfer.step) { false }
        link.dropEverything = false
        #expect(link.run(step: transfer.step) { transfer.done })
        #expect(transfer.matches, "received \(transfer.received.count) of \(transfer.outgoing.count) bytes")
    }

    @Test func connectToClosedPortIsRefused() throws {
        let link = SimulatedLink()
        let client = try link.a.connect(to: TCPEndpoint(link.b.address, 9), now: 0)
        #expect(link.run { client.state == .closed })
        #expect(client.error == .refused)
    }

    @Test func connectTimesOutWhenNothingAnswers() throws {
        let link = SimulatedLink()
        link.dropEverything = true
        let client = try link.a.connect(to: TCPEndpoint(link.b.address, 80), now: 0)
        #expect(link.run(maxTime: 2000) { client.state == .closed })
        #expect(client.error == .timedOut)
    }

    @Test func abortResetsThePeer() throws {
        let link = SimulatedLink()
        let (client, server) = try open(link)
        link.b.abort(server)
        #expect(link.run { client.state == .closed })
        #expect(client.error == .reset)
    }

    @Test func mssComesFromTheMTU() throws {
        let link = SimulatedLink(mtu: 16000)
        let (client, server) = try open(link)
        #expect(client.peerMSS == 16000 - 60)
        let transfer = Transfer(link: link, from: link.a, client, to: link.b, server, data: pattern(200_000, seed: 5))
        #expect(link.run(step: transfer.step) { transfer.done })
        #expect(link.maxSegment == 16000 - 40)
        #expect(transfer.matches, "received \(transfer.received.count) of \(transfer.outgoing.count) bytes")
    }

    @Test func sequenceNumbersWrap() throws {
        #expect(seqLT(0xFFFF_FFF0, 0x10))
        #expect(seqGT(0x10, 0xFFFF_FFF0))
        #expect(seqLE(5, 5) && seqGE(5, 5))
    }
}

@Suite struct NetStackTests {
    /// Two async stacks joined in memory, with an echo server on one of them.
    @Test func echoOverTwoStacks() async throws {
        final class Box: @unchecked Sendable { var stack: NetStack? }
        let toA = Box()
        let toB = Box()
        let a = NetStack(address: IPv6Address("fd00::1")!, mtu: 1500) { packet in toB.stack?.deliver(packet) }
        let b = NetStack(address: IPv6Address("fd00::2")!, mtu: 1500) { packet in toA.stack?.deliver(packet) }
        toA.stack = a
        toB.stack = b
        defer { a.stop(); b.stop() }

        b.listen(port: 7)
        let server = Task {
            let connection = try await b.accept(port: 7)
            let reader = StreamReader(connection)
            while true {
                let chunk = try await reader.readSome(max: 65536)
                if chunk.isEmpty { break }
                try await connection.write(chunk)
            }
            connection.close()
        }

        let client = try await a.connect(to: IPv6Address("fd00::2")!, port: 7)
        let message = pattern(500_000, seed: 7)
        let writer = Task { try await client.write(message); client.close() }
        var echoed = Data()
        while true {
            let chunk = try await withTimeout(10, "echo") { try await client.readSome(max: 65536) }
            if chunk.isEmpty { break }
            echoed.append(chunk)
        }
        try await writer.value
        try await server.value
        #expect(echoed == message, "echoed \(echoed.count) of \(message.count) bytes")
    }

    @Test func connectToNothingIsRefused() async throws {
        final class Box: @unchecked Sendable { var stack: NetStack? }
        let toA = Box()
        let toB = Box()
        let a = NetStack(address: IPv6Address("fd00::1")!, mtu: 1500) { packet in toB.stack?.deliver(packet) }
        let b = NetStack(address: IPv6Address("fd00::2")!, mtu: 1500) { packet in toA.stack?.deliver(packet) }
        toA.stack = a
        toB.stack = b
        defer { a.stop(); b.stop() }
        await #expect(throws: TCPError.refused) {
            _ = try await a.connect(to: IPv6Address("fd00::2")!, port: 4444, timeout: 5)
        }
    }
}
