import Foundation
import Testing
@testable import Link

/// A stand-in for the device's RemoteXPC side, driven over an in-memory pipe.
final class FakeDevice {
    let end: PipeEnd
    let tap: HTTP2ConnectionBehaviour.FrameTap
    var partial: [UInt32: Data] = [:]
    var received: [(UInt32, XPCMessage)] = []

    init(_ end: PipeEnd) {
        self.end = end
        tap = HTTP2ConnectionBehaviour.FrameTap(end)
    }

    /// Reads the client preface and answers with SETTINGS, as the device does.
    func accept() async throws {
        #expect(try await tap.prefix(24) == HTTP2Frame.connectionPreface)
        try await end.write(HTTP2Frame.settings([(.maxConcurrentStreams, 100), (.initialWindowSize, 1_048_576)]).encoded())
        try await end.write(HTTP2Frame.windowUpdate(streamID: 0, increment: 983_041).encoded())
    }

    /// Reads frames until `count` XPC messages have arrived.
    func messages(_ count: Int) async throws -> [(UInt32, XPCMessage)] {
        while received.count < count {
            let frame = try await tap.frame()
            guard frame.kind == .data else { continue }
            var buffer = partial[frame.streamID, default: Data()]
            buffer.append(frame.dataBytes)
            while let (message, used) = try XPCMessage.parse(buffer) {
                buffer.removeFirst(used)
                received.append((frame.streamID, message))
            }
            partial[frame.streamID] = buffer
        }
        let out = Array(received.prefix(count))
        received.removeFirst(count)
        return out
    }

    func send(_ message: XPCMessage, on stream: UInt32, splitAt: Int? = nil) async throws {
        let bytes = message.encoded()
        if let splitAt {
            try await end.write(HTTP2Frame.data(streamID: stream, bytes.prefix(splitAt)).encoded())
            try await end.write(HTTP2Frame.data(streamID: stream, bytes.dropFirst(splitAt)).encoded())
        } else {
            try await end.write(HTTP2Frame.data(streamID: stream, bytes).encoded())
        }
    }
}

@Suite struct RemoteXPCAndRSD {
    static let peerInfo: XPCDict = [
        "MessageType": "Handshake",
        "MessagingProtocolVersion": .uint64(7),
        "UUID": .uuid(UUID(uuidString: "11111111-2222-3333-4444-555555555555")!),
        "Properties": [
            "ProductType": "iPhone17,1",
            "OSVersion": "27.2.1",
            "UniqueDeviceID": "00008140-TEST",
        ],
        "Services": [
            "com.apple.coredevice.appservice": [
                "Entitlement": "com.apple.private.CoreDevice.canInstallCustomerContent",
                "Port": "60105",
                "Properties": [
                    "UsesRemoteXPC": true,
                    "Features": ["com.apple.coredevice.feature.launchapplication", "com.apple.coredevice.feature.listapps"],
                    "ServiceVersion": .int64(1),
                ],
            ],
            "com.apple.mobile.lockdown.remote.trusted": [
                "Entitlement": "com.apple.mobile.lockdown.remote.trusted",
                "Port": "60110",
                "Properties": ["ServiceVersion": .int64(1)],
            ],
        ],
    ]

    @Test func handshakeSequenceAndPeerInfo() async throws {
        let (client, server) = PipeEnd.pair()
        let device = FakeDevice(server)

        let discovery = Task { try await RSDClient.discover(on: client, hostUUID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!, sendHandshake: true, timeout: 5) }
        try await device.accept()

        let opening = try await device.messages(4)
        #expect(opening[0].0 == 1)
        #expect(opening[0].1.encoded() == XPCMessageWrapper.emptyRequest)
        #expect(opening[1].0 == 1 && opening[1].1.flags.rawValue == 0x201 && opening[1].1.body == nil)
        #expect(opening[2].0 == 3 && opening[2].1.flags.rawValue == 0x400001 && opening[2].1.body == nil)
        let handshake = opening[3].1
        #expect(opening[3].0 == 1)
        #expect(handshake.messageID == 1)
        #expect(handshake.body?["MessageType"]?.string == "Handshake")
        #expect(handshake.body?["MessagingProtocolVersion"] == .uint64(7))
        #expect(handshake.body?["Properties"]?["RemoteXPCVersionFlags"] == .uint64(0x0100_0000_0000_0006))

        try await device.send(XPCMessage(flags: [.alwaysSet], messageID: 0), on: 3)
        try await device.send(XPCMessage(flags: [.alwaysSet, .dataPresent], messageID: 0, body: .dictionary(Self.peerInfo)), on: 1, splitAt: 50)

        let info = try await discovery.value
        #expect(info.properties["ProductType"]?.string == "iPhone17,1")
        #expect(info.services.map(\.name) == ["com.apple.coredevice.appservice", "com.apple.mobile.lockdown.remote.trusted"])
        let app = try #require(info.service("com.apple.coredevice.appservice"))
        #expect(app.port == 60105)
        #expect(app.usesRemoteXPC)
        #expect(app.features.contains("com.apple.coredevice.feature.listapps"))
        #expect(info.services(withFeature: "com.apple.coredevice.feature.launchapplication").map(\.name) == ["com.apple.coredevice.appservice"])
        #expect(!info.service("com.apple.mobile.lockdown.remote.trusted")!.usesRemoteXPC)
        #expect(RSDCommands.render(info).contains("com.apple.coredevice.appservice  port 60105  remotexpc  v1"))
    }

    @Test func peerInfoWithoutHostHandshake() async throws {
        let (client, server) = PipeEnd.pair()
        let device = FakeDevice(server)
        let session = Task { try await RSDClient.connect(on: client, timeout: 5) }
        try await device.accept()
        let opening = try await device.messages(3)
        #expect(opening.map(\.0) == [1, 1, 3])
        try await device.send(XPCMessage(flags: [.alwaysSet, .dataPresent], messageID: 2, body: .dictionary(Self.peerInfo)), on: 1)
        try await server.write(HTTP2Frame(.rstStream, streamID: 1, payload: hex("00000005")).encoded())
        let rsd = try await session.value
        #expect(rsd.info.services.count == 2)
        await #expect(throws: HTTP2Error.self) { _ = try await rsd.connection.receive() }
        await rsd.close()
    }

    @Test func receiveTimesOutWithoutKillingConnection() async throws {
        let (client, server) = PipeEnd.pair()
        let device = FakeDevice(server)
        let connection = RemoteXPCConnection(stream: client)
        async let connected: Void = connection.connect(timeout: 5)
        try await device.accept()
        try await connected
        _ = try await device.messages(3)

        await #expect(throws: StreamError.self) { _ = try await connection.receiveDictionary(timeout: 0.2) }
        try await device.send(.request(["late": true], messageID: 1, wantingReply: false), on: 3)
        let reply = try await connection.receiveDictionary(timeout: 2)
        #expect(reply["late"]?.bool == true)
        await connection.close()
    }
}
