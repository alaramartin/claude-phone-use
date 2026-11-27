import Foundation
import Testing
@testable import Link

@Suite struct XPCPairingTests {
    @Test func valuesConvertBothWays() {
        let value: PairValue = [
            "message": ["plain": ["_0": ["event": ["_0": ["pairingData": ["_0": [
                "data": .data(Data([1, 2, 3])), "kind": "setupManualPairing", "startNewSession": true,
            ]]]]]]],
            "originatedBy": "host",
            "sequenceNumber": .uint(4),
        ]
        let xpc = value.xpc
        #expect(xpc["sequenceNumber"] == .uint64(4))
        #expect(PairValue(xpc: xpc).at("message", "plain", "_0", "event", "_0", "pairingData", "_0", "data")?.bytes == Data([1, 2, 3]))
        #expect(PairValue(xpc: .int64(-3)) == .int(-3))
        #expect(PairValue(xpc: .uint64(9)) == .int(9))
    }

    /// The handshake over RemoteXPC, as the untrusted tunnel service on the USB link carries it.
    @Test func handshakeOverRemoteXPC() async throws {
        let (client, deviceEnd) = PipeEnd.pair()
        let device = FakeDevice(deviceEnd)
        let connection = RemoteXPCConnection(stream: client)
        async let connected: Void = connection.connect()
        try await device.accept()
        try await connected
        _ = try await device.messages(3)

        let channel = ControlChannel(transport: XPCControlTransport(connection: connection))
        channel.unsignedSequenceNumbers = true
        async let reply = channel.handshake()

        let (stream, message) = try #require(try await device.messages(1).first)
        #expect(stream == RemoteXPCConnection.rootStream)
        let body = try #require(message.body?.dictionary)
        #expect(body["mangledTypeName"] == .string(XPCControlTransport.envelopeType))
        let envelope = try #require(body["value"]?.dictionary)
        #expect(envelope["sequenceNumber"] == .uint64(0))
        #expect(envelope["originatedBy"] == "host")
        let handshake = PairValue(xpc: .dictionary(envelope)).at("message", "plain", "_0", "request", "_0", "handshake", "_0")
        #expect(handshake?["wireProtocolVersion"] == 19)

        let answer: PairValue = [
            "message": ["plain": ["_0": ["response": ["_1": ["handshake": ["_0": [
                "wireProtocolVersion": 26,
                "peerDeviceInfo": ["identifier": "00008140-USB", "model": "iPhone17,1"],
            ]]]]]]],
            "originatedBy": "device",
            "sequenceNumber": .uint(0),
        ]
        try await device.send(.request(["mangledTypeName": .string(XPCControlTransport.envelopeType), "value": answer.xpc],
                                       messageID: 1, wantingReply: false), on: RemoteXPCConnection.rootStream)
        let parsed = try await reply
        #expect(parsed.wireProtocolVersion == 26)
        #expect(parsed.deviceIdentifier == "00008140-USB")
        await connection.close()
    }
}
