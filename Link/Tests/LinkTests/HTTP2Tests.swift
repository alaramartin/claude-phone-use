import Foundation
import Testing
@testable import Link

/// One end of an in-memory duplex byte pipe.
final class PipeEnd: ByteStream {
    let incoming = AsyncQueue<Data>()
    weak var peer: PipeEnd?
    private var leftover = Data()

    static func pair() -> (PipeEnd, PipeEnd) {
        let a = PipeEnd(), b = PipeEnd()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    func readSome(max: Int) async throws -> Data {
        if leftover.isEmpty {
            do { leftover = try await incoming.next() } catch is CancellationError { throw CancellationError() } catch { return Data() }
        }
        let out = Data(leftover.prefix(max))
        leftover = Data(leftover.dropFirst(out.count))
        return out
    }

    func write(_ data: Data) async throws {
        guard let peer else { throw StreamError.closed }
        peer.incoming.push(data)
    }

    func close() {
        peer?.incoming.finish(StreamError.closed)
        incoming.finish(StreamError.closed)
    }
}

@Suite struct HTTP2Frames {
    @Test func preface() {
        #expect(HTTP2Frame.connectionPreface == hex("505249202a20485454502f322e300d0a0d0a534d0d0a0d0a"))
    }

    @Test func settings() {
        let frame = HTTP2Frame.settings([(.maxConcurrentStreams, 100), (.initialWindowSize, 16_777_216)])
        #expect(frame.encoded() == hex("00000c 04 00 00000000 0003 00000064 0004 01000000"))
        #expect(HTTP2Frame.settingsAck.encoded() == hex("000000 04 01 00000000"))
    }

    @Test func windowUpdate() {
        #expect(HTTP2Frame.windowUpdate(streamID: 0, increment: 16_711_681).encoded() == hex("000004 08 00 00000000 00ff0001"))
    }

    @Test func headersAndData() {
        #expect(HTTP2Frame.emptyHeaders(streamID: 1).encoded() == hex("000000 01 04 00000001"))
        #expect(HTTP2Frame.data(streamID: 3, Data([0xaa, 0xbb]), endStream: true).encoded() == hex("000002 00 01 00000003 aabb"))
    }

    @Test func parse() throws {
        let bytes = hex("000006 04 00 00000000 0004 00010000") + hex("000004 08 00 00000003 0000ffff") + hex("0000")
        let (first, used) = try #require(HTTP2Frame.parse(bytes))
        #expect(first.kind == .settings)
        #expect(first.settingsValues.map(\.0) == [4])
        #expect(first.settingsValues.map(\.1) == [65536])
        let (second, used2) = try #require(HTTP2Frame.parse(bytes.dropFirst(used)))
        #expect(second.kind == .windowUpdate)
        #expect(second.streamID == 3)
        #expect(second.windowIncrement == 65535)
        #expect(HTTP2Frame.parse(bytes.dropFirst(used + used2)) == nil)
    }

    @Test func paddedData() {
        let frame = HTTP2Frame(.data, flags: .padded, streamID: 1, payload: hex("02 aabbcc 0000"))
        #expect(frame.dataBytes == hex("aabbcc"))
    }

    @Test func goawayCode() {
        let frame = HTTP2Frame(.goaway, streamID: 0, payload: hex("00000003 00000001 6869"))
        #expect(frame.errorCode == 1)
    }
}

@Suite struct HTTP2ConnectionBehaviour {
    /// Reads frames from the server end of a pipe.
    final class FrameTap {
        let end: PipeEnd
        var buffer = Data()
        init(_ end: PipeEnd) { self.end = end }

        func prefix(_ n: Int) async throws -> Data {
            while buffer.count < n { buffer.append(try await end.readSome(max: 65536)) }
            let out = buffer.prefix(n)
            buffer.removeFirst(n)
            return Data(out)
        }

        func frame() async throws -> HTTP2Frame {
            while true {
                if let (frame, used) = HTTP2Frame.parse(buffer) {
                    buffer.removeFirst(used)
                    return frame
                }
                let more = try await end.readSome(max: 65536)
                if more.isEmpty { throw StreamError.closed }
                buffer.append(more)
            }
        }
    }

    @Test func opensAcknowledgesAndSplitsData() async throws {
        let (client, server) = PipeEnd.pair()
        let connection = HTTP2Connection(stream: client)
        let tap = FrameTap(server)
        try await connection.start()
        #expect(try await tap.prefix(24) == HTTP2Frame.connectionPreface)
        #expect(try await tap.frame().kind == .settings)
        #expect(try await tap.frame().kind == .windowUpdate)

        try await server.write(HTTP2Frame.settings([(.maxFrameSize, 16_384), (.initialWindowSize, 20_000)]).encoded())
        try await connection.waitForPeerSettings(timeout: 2)
        let ack = try await tap.frame()
        #expect(ack.kind == .settings && ack.flags.contains(.ack))

        try await server.write(HTTP2Frame(.ping, streamID: 0, payload: Data(repeating: 7, count: 8)).encoded())
        let pong = try await tap.frame()
        #expect(pong.kind == .ping && pong.flags.contains(.ack) && pong.payload == Data(repeating: 7, count: 8))

        try await connection.openStream(1)
        #expect(try await tap.frame() == .emptyHeaders(streamID: 1))

        let big = Data((0..<30_000).map { UInt8($0 % 251) })
        let sending = Task { try await connection.sendData(big, on: 1) }
        let a = try await tap.frame()
        let b = try await tap.frame()
        #expect(a.payload.count == 16_384)
        #expect(b.payload.count == 20_000 - 16_384)
        try await server.write(HTTP2Frame.windowUpdate(streamID: 1, increment: 50_000).encoded())
        let c = try await tap.frame()
        try await sending.value
        #expect(a.payload + b.payload + c.payload == big)

        try await server.write(HTTP2Frame.data(streamID: 3, Data([1, 2, 3])).encoded())
        let event = try await connection.events.next()
        guard case .data(let id, let bytes, _) = event else { Issue.record("expected data"); return }
        #expect(id == 3 && bytes == Data([1, 2, 3]))
        await connection.close()
    }

    @Test func goawayEndsEvents() async throws {
        let (client, server) = PipeEnd.pair()
        let connection = HTTP2Connection(stream: client)
        try await connection.start()
        try await server.write(HTTP2Frame(.goaway, streamID: 0, payload: hex("00000000 00000002")).encoded())
        await #expect(throws: HTTP2Error.self) { _ = try await connection.events.next() }
    }
}
