import CryptoKit
import Foundation
import Testing
@testable import Link

@Suite struct TLV8Tests {
    @Test func encodesShortItems() {
        let tlv = TLV8([(.state, Data([1])), (.method, Data([0]))])
        #expect(tlv.encoded() == Data([0x06, 0x01, 0x01, 0x00, 0x01, 0x00]))
    }

    @Test func fragmentsLongValuesAndJoinsThem() throws {
        let key = Data((0..<384).map { UInt8($0 & 0xFF) })
        let encoded = TLV8([(.publicKey, key), (.proof, Data(repeating: 7, count: 64))]).encoded()
        let bytes = [UInt8](encoded)
        #expect(bytes[0] == 0x03 && bytes[1] == 255)
        #expect(bytes[257] == 0x03 && bytes[258] == 129)
        #expect(encoded.count == 2 + 255 + 2 + 129 + 2 + 64)
        let decoded = try TLV8.decode(encoded)
        #expect(decoded[.publicKey] == key)
        #expect(decoded[.proof]?.count == 64)
        #expect(decoded.items.count == 2)
    }

    @Test func exactly255BytesThenAnotherItem() throws {
        let value = Data(repeating: 0xAB, count: 255)
        let tlv = TLV8([(.encryptedData, value), (.state, Data([5]))])
        let decoded = try TLV8.decode(tlv.encoded())
        #expect(decoded[.encryptedData] == value)
        #expect(decoded[.state] == Data([5]))
    }

    @Test func separatorKeepsSameTypeItemsApart() throws {
        let tlv = TLV8([(.identifier, Data("a".utf8)), (.identifier, Data("b".utf8))])
        let encoded = tlv.encoded()
        #expect(encoded == Data([0x01, 0x01, 0x61, 0xFF, 0x00, 0x01, 0x01, 0x62]))
        #expect(try TLV8.decode(encoded).items.count == 2)
    }

    @Test func emptyValue() throws {
        let encoded = TLV8([(.state, Data([4])), (.error, Data())]).encoded()
        #expect(encoded == Data([0x06, 0x01, 0x04, 0x07, 0x00]))
        #expect(try TLV8.decode(encoded)[.error] == Data())
    }

    @Test func truncatedInputFails() {
        #expect(throws: TLV8.DecodeError.self) { try TLV8.decode(Data([0x06, 0x05, 0x01])) }
    }
}

@Suite struct OPACKTests {
    @Test func smallValues() throws {
        #expect(OPACK.encode(true) == Data([0x01]))
        #expect(OPACK.encode(false) == Data([0x02]))
        #expect(OPACK.encode(.null) == Data([0x04]))
        #expect(OPACK.encode(0) == Data([0x08]))
        #expect(OPACK.encode(39) == Data([0x2F]))
        #expect(OPACK.encode(40) == Data([0x30, 40]))
        #expect(OPACK.encode(1000) == Data([0x31, 0xE8, 0x03]))
        #expect(OPACK.encode(-1) == Data([0x30, 0xFF]))
        #expect(OPACK.encode("abc") == Data([0x43, 0x61, 0x62, 0x63]))
        #expect(OPACK.encode(.data(Data([1, 2]))) == Data([0x72, 0x01, 0x02]))
        #expect(OPACK.encode(.array([1, 2])) == Data([0xD2, 0x09, 0x0A]))
    }

    @Test func sizedStringsAndData() throws {
        let long = String(repeating: "x", count: 40)
        let encoded = OPACK.encode(.string(long))
        #expect(encoded.prefix(2) == Data([0x61, 40]))
        #expect(try OPACK.decode(encoded) == .string(long))
        let blob = Data(repeating: 9, count: 300)
        let encodedBlob = OPACK.encode(.data(blob))
        #expect(encodedBlob.prefix(3) == Data([0x92, 0x2C, 0x01]))
        #expect(try OPACK.decode(encodedBlob) == .data(blob))
    }

    @Test func dictionaryRoundTrip() throws {
        let info: PairValue = [
            "altIRK": .data(Data(repeating: 0xE9, count: 16)),
            "btAddr": "11:22:33:44:55:66",
            "mac": .data(Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66])),
            "model": "computer-model",
            "name": "host",
            "count": 70000,
            "flag": true,
        ]
        let encoded = OPACK.encode(info)
        #expect(encoded.first == 0xE7)
        #expect(try OPACK.decode(encoded) == info)
    }

    @Test func handBuiltDictionaryWithReference() throws {
        // {"a": "hello", "b": <reference to object 1, "hello">}; object 0 is the key "a".
        let bytes = Data([0xE2, 0x41, 0x61, 0x45, 0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x41, 0x62, 0xA1])
        #expect(try OPACK.decode(bytes) == ["a": "hello", "b": "hello"])
    }

    @Test func terminatedContainers() throws {
        let items = PairValue.array((0..<20).map { .int(Int64($0)) })
        let encoded = OPACK.encode(items)
        #expect(encoded.first == 0xDF && encoded.last == 0x03)
        #expect(try OPACK.decode(encoded) == items)
        #expect(try OPACK.decode(Data([0xEF, 0x41, 0x6B, 0x09, 0x03])) == ["k": 1])
    }
}

@Suite struct BigUIntTests {
    @Test func bytesRoundTrip() {
        let data = Data(hex: "0102030405060708090a0b0c0d")!
        #expect(BigUInt(data).bytes == data)
        #expect(BigUInt(Data([0, 0, 5])).bytes == Data([5]))
        #expect(BigUInt().bytes == Data([0]))
        #expect(BigUInt(5).bytes(padded: 4) == Data([0, 0, 0, 5]))
    }

    @Test func arithmetic() {
        let a = BigUInt(hex: "ffffffffffffffffffffffff")!
        let b = BigUInt(hex: "1")!
        #expect((a + b).description == "01000000000000000000000000")
        #expect(((a + b) - b) == a)
        #expect((BigUInt(hex: "ffffffff")! * BigUInt(hex: "ffffffff")!).description == "fffffffe00000001")
        let (q, r) = BigUInt.divide(BigUInt(hex: "123456789abcdef0123456789abcdef")!, BigUInt(hex: "fedcba987654321")!)
        #expect(q * BigUInt(hex: "fedcba987654321")! + r == BigUInt(hex: "123456789abcdef0123456789abcdef")!)
        #expect(r < BigUInt(hex: "fedcba987654321")!)
    }

    @Test func divisionAgainstMultiplication() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let dividend = BigUInt(Data((0..<Int.random(in: 1...80, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }))
            let divisor = BigUInt(Data((0..<Int.random(in: 1...40, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }))
            if divisor.isZero { continue }
            let (q, r) = BigUInt.divide(dividend, divisor)
            #expect(q * divisor + r == dividend)
            #expect(r < divisor)
        }
    }

    @Test func divisionEdgeCaseNeedingAddBack() {
        let dividend = BigUInt(hex: "7fffffff800000010000000000000000")!
        let divisor = BigUInt(hex: "800000000000000000000003")!
        let (q, r) = BigUInt.divide(dividend, divisor)
        #expect(q * divisor + r == dividend)
        #expect(r < divisor)
    }

    @Test func modularPower() {
        #expect(BigUInt(4).power(BigUInt(13), modulus: BigUInt(497)) == BigUInt(445))
        let p = BigUInt(hex: "ffffffffffffffc5")!
        #expect(BigUInt(3).power(p - BigUInt(1), modulus: p) == BigUInt(1))
    }
}

@Suite struct SRPTests {
    static func hex(_ text: String) -> BigUInt { BigUInt(hex: text.replacingOccurrences(of: " ", with: ""))! }

    /// RFC 5054 appendix B, which uses the same k, x, u and premaster formulas with SHA-1.
    @Test func rfc5054Vectors() throws {
        let group = SRPGroup.rfc5054TestGroup
        let salt = Data(hex: "BEB25379D1A8581EB5A727673A2441EE")!
        #expect(group.multiplier == Self.hex("7556AA04 5AEF2CDD 07ABAF0F 665C3E81 8913186F"))
        #expect(group.passwordHash(username: "alice", password: "password123", salt: salt) == Self.hex("94B7555A ABE9127C C58CCF49 93DB6CF8 4D16C124"))
        let v = Self.hex("""
            7E273DE8 696FFC4F 4E337D05 B4B375BE B0DDE156 9E8FA00A 9886D812 9BADA1F1 822223CA 1A605B53 0E379BA4 729FDC59 \
            F105B478 7E5186F5 C671085A 1447B52A 48CF1970 B4FB6F84 00BBF4CE BFBB1681 52E08AB5 EA53D15C 1AFF87B2 B9DA6E04 \
            E058AD51 CC72BFC9 033B564E 26480D78 E955A5E2 9E7AB245 DB2BE315 E2099AFB
            """)
        #expect(group.verifier(username: "alice", password: "password123", salt: salt) == v)
        let a = Self.hex("60975527 035CF2AD 1989806F 0407210B C81EDC04 E2762A56 AFD529DD DA2D4393")
        let b = Self.hex("E487CB59 D31AC550 471E81F0 0F6928E0 1DDA08E9 74A004F4 9E61F5D1 05284D20")
        let expectedA = Self.hex("""
            61D5E490 F6F1B795 47B0704C 436F523D D0E560F0 C64115BB 72557EC4 4352E890 3211C046 92272D8B 2D1A5358 A2CF1B6E \
            0BFCF99F 921530EC 8E393561 79EAE45E 42BA92AE ACED8251 71E1E8B9 AF6D9C03 E1327F44 BE087EF0 6530E69F 66615261 \
            EEF54073 CA11CF58 58F0EDFD FE15EFEA B349EF5D 76988A36 72FAC47B 0769447B
            """)
        let expectedB = Self.hex("""
            BD0C6151 2C692C0C B6D041FA 01BB152D 4916A1E7 7AF46AE1 05393011 BAF38964 DC46A067 0DD125B9 5A981652 236F99D9 \
            B681CBF8 7837EC99 6C6DA044 53728610 D0C6DDB5 8B318885 D7D82C7F 8DEB75CE 7BD4FBAA 37089E6F 9C6059F3 88838E7A \
            00030B33 1EB76840 910440B1 B27AAEAE EB4012B7 D7665238 A8E3FB00 4B117B58
            """)
        let premaster = Self.hex("""
            B0DC82BA BCF30674 AE450C02 87745E79 90A3381F 63B387AA F271A10D 233861E3 59B48220 F7C4693C 9AE12B0A 6F67809F \
            0876E2D0 13800D6C 41BB59B6 D5979B5C 00A172B4 A2A5903A 0BDCAF8A 709585EB 2AFAFA8F 3499B200 210DCC1F 10EB3394 \
            3CD67FC8 8A2F39A4 BE5BEC4E C0A3212D C346D7E4 74B29EDE 8A469FFE CA686E5A
            """)

        var client = SRPClient(group: group, username: "alice", password: "password123", privateValue: a)
        let server = SRPServer(group: group, username: "alice", password: "password123", salt: salt, privateValue: b)
        #expect(client.publicValue == expectedA)
        #expect(server.publicValue == expectedB)
        #expect(group.scrambler(expectedA, expectedB) == Self.hex("CE38B959 3487DA98 554ED47D 70A7AE5F 462EF019"))
        try client.process(salt: salt, serverPublic: expectedB.bytes)
        #expect(client.premaster == premaster)
        var serverSide = server
        try serverSide.process(clientPublic: expectedA.bytes)
        #expect(serverSide.premaster == premaster)
    }

    /// The pair-setup group, against values computed separately with Python integers.
    @Test func pairSetupVectors() throws {
        let values = SRPVectors.values
        let salt = Data(hex: values["salt"]!)!
        let a = BigUInt(hex: values["a"]!)!
        let b = BigUInt(hex: values["b"]!)!
        var client = SRPClient(password: "000000", privateValue: a)
        var server = SRPServer(password: "000000", salt: salt, privateValue: b)
        #expect(server.verifier == BigUInt(hex: values["v"]!)!)
        #expect(client.publicValue.bytes.hex == values["A"])
        #expect(server.publicValue.bytes.hex == values["B"])
        #expect(SRPGroup.pairSetup.scrambler(client.publicValue, server.publicValue).bytes.hex == values["u"])
        try client.process(salt: salt, serverPublic: server.publicValue.bytes)
        #expect(client.premaster.bytes.hex == values["S"])
        #expect(client.key.hex == values["K"])
        #expect(client.proof.hex == values["M1"])
        try server.process(clientPublic: client.publicValue.bytes)
        try server.verifyClient(proof: client.proof)
        #expect(server.proof.hex == values["M2"])
        try client.verifyServer(proof: server.proof)
    }

    @Test func wrongPasswordFails() throws {
        let salt = randomBytes(16)
        var client = SRPClient(password: "000001")
        var server = SRPServer(password: "000000", salt: salt)
        try client.process(salt: salt, serverPublic: server.publicValue.bytes)
        try server.process(clientPublic: client.publicValue.bytes)
        #expect(throws: SRPError.clientProofMismatch) { try server.verifyClient(proof: client.proof) }
    }
}

@Suite struct ControlChannelTests {
    @Test func frameMatchesTheMeasuredHandshake() throws {
        let body = Data(#"{"message":{"plain":{"_0":{"request":{"_0":{"handshake":{"_0":{"hostOptions":{"attemptPairVerify":true},"wireProtocolVersion":19}}}}}}},"originatedBy":"host","sequenceNumber":0}"#.utf8)
        let frame = try RPPairingFrame.encode(body)
        #expect(frame.prefix(9) == Data("RPPairing".utf8))
        #expect(frame[9] == UInt8(body.count >> 8) && frame[10] == UInt8(body.count & 0xFF))
        let ours: PairValue = ["message": ["plain": ["_0": ["request": ["_0": ["handshake": ["_0": [
            "hostOptions": ["attemptPairVerify": true], "wireProtocolVersion": 19,
        ]]]]]]], "originatedBy": "host", "sequenceNumber": 0]
        #expect(try ours.jsonData() == body)
    }

    @Test func parsesTheMeasuredReply() throws {
        let reply = Data(#"{"response":{"_1":{"handshake":{"_0":{"wireProtocolVersion":26,"minimumSupportedWireProtocolVersion":8,"deviceOptions":{"allowsFreePairing":false,"allowsPairSetup":false,"allowsPinlessPairing":false,"allowsIncomingTunnelConnections":true,"allowsPromptlessAutomationPairingUpgrade":false,"allowsSharingSensitiveInfo":true}}}}}}"#.utf8)
        let value = try PairValue.fromJSON(reply)
        let handshake = HandshakeReply(raw: value.at("response", "_1", "handshake", "_0")!)
        #expect(handshake.wireProtocolVersion == 26)
        #expect(handshake.minimumSupportedWireProtocolVersion == 8)
        #expect(handshake.deviceOptions["allowsPairSetup"] == .bool(false))
        #expect(handshake.deviceOptions["allowsIncomingTunnelConnections"] == .bool(true))
    }

    @Test func dataTravelsAsBase64() throws {
        let value: PairValue = ["data": .data(Data([1, 2, 3]))]
        #expect(String(decoding: try value.jsonData(), as: UTF8.self) == #"{"data":"AQID"}"#)
        #expect(try PairValue.fromJSON(value.jsonData())["data"]?.bytes == Data([1, 2, 3]))
    }

    @Test func streamNonce() {
        #expect(StreamKeys.nonce(0) == Data(count: 12))
        #expect(StreamKeys.nonce(258) == Data([2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        #expect(ChaCha.labelNonce("PV-Msg03") == Data([0, 0, 0, 0]) + Data("PV-Msg03".utf8))
    }

    @Test func sequenceNumbersAndEncryptedRoundTrip() async throws {
        let (hostEnd, deviceEnd) = MemoryStream.pair()
        let host = ControlChannel(transport: FramedTransport(hostEnd))
        let device = ControlChannel(transport: FramedTransport(deviceEnd), originatedBy: "device")
        let secret = randomBytes(32)
        host.keys = StreamKeys(secret: secret)
        device.keys = StreamKeys(secret: secret, asDevice: true)

        try await host.sendPlain(["event": ["_0": ["ping": [:]]]])
        try await host.sendEncrypted(["request": ["_0": ["hello": "there"]]])
        try await host.sendEncrypted(["request": ["_0": ["second": 2]]])
        #expect(host.sequenceNumber == 3)

        guard case .plain(let first) = try await device.receive() else { Issue.record("expected plain"); return }
        #expect(first.at("event", "_0", "ping") != nil)
        guard case .encrypted(let second) = try await device.receive() else { Issue.record("expected encrypted"); return }
        #expect(second.at("request", "_0", "hello") == "there")
        guard case .encrypted(let third) = try await device.receive() else { Issue.record("expected encrypted"); return }
        #expect(third.at("request", "_0", "second") == 2)

        try await device.sendEncrypted(["response": ["_1": ["ok": true]]])
        guard case .encrypted(let answer) = try await host.receive() else { Issue.record("expected encrypted"); return }
        #expect(answer.at("response", "_1", "ok") == true)
    }
}

@Suite struct PairingFlowTests {
    @Test func setupThenVerifyThenListener() async throws {
        let (hostEnd, deviceEnd) = MemoryStream.pair()
        let device = FakePairingDevice(stream: deviceEnd)
        let serving = Task { await device.serve() }
        defer { serving.cancel() }

        let channel = ControlChannel(transport: FramedTransport(hostEnd))
        let handshake = try await channel.handshake()
        #expect(handshake.wireProtocolVersion == 26)
        #expect(handshake.deviceIdentifier == device.identifier)

        let setup = try await PairSetup.run(channel, hostName: "test-host")
        #expect(setup.deviceSignatureValid)
        #expect(setup.record.deviceIdentifier == device.identifier)
        #expect(setup.record.devicePublicKey == device.signingKey.publicKey.rawRepresentation)
        #expect(setup.deviceInfo?["name"] == "Fake iPhone")
        #expect(setup.record.deviceAltIRK == Data(repeating: 0xA5, count: 16))
        #expect(device.pairedHosts[setup.record.hostIdentifier] == setup.record.hostPublicKey)

        let saved = try PairRecord(plist: try setup.record.plist())
        #expect(saved == PairRecord(hostIdentifier: setup.record.hostIdentifier, hostPrivateKey: setup.record.hostPrivateKey,
                                    hostName: "test-host", deviceIdentifier: setup.record.deviceIdentifier,
                                    devicePublicKey: setup.record.devicePublicKey, deviceInfo: setup.record.deviceInfo,
                                    created: saved.created))

        let (secondHost, secondDevice) = MemoryStream.pair()
        let device2 = FakePairingDevice(stream: secondDevice)
        device2.pairedHosts = device.pairedHosts
        let serving2 = Task { await device2.serve() }
        defer { serving2.cancel() }
        let verifyChannel = ControlChannel(transport: FramedTransport(secondHost))
        _ = try await verifyChannel.handshake()
        var record = saved
        record.devicePublicKey = device2.signingKey.publicKey.rawRepresentation
        let session = try await PairVerify.run(verifyChannel, record: record, strictDeviceSignature: true)
        #expect(session.deviceSignatureValid == true)
        #expect(session.deviceIdentifier == device2.identifier)
        #expect(session.sharedSecret.count == 32)

        let listener = try await verifyChannel.createTCPListener(psk: session.sharedSecret)
        #expect(listener.port == 50123)
        #expect(device2.lastListenerKey == session.sharedSecret.base64EncodedString())
    }

    @Test func verifyWithUnknownHostIsRefused() async throws {
        let (hostEnd, deviceEnd) = MemoryStream.pair()
        let device = FakePairingDevice(stream: deviceEnd)
        let serving = Task { await device.serve() }
        defer { serving.cancel() }
        let channel = ControlChannel(transport: FramedTransport(hostEnd))
        _ = try await channel.handshake()
        await #expect(throws: PairingError.self) {
            _ = try await PairVerify.run(channel, record: PairRecord(hostName: "stranger"))
        }
    }

    @Test func strictVerifyRejectsWrongDeviceKey() async throws {
        let (hostEnd, deviceEnd) = MemoryStream.pair()
        let device = FakePairingDevice(stream: deviceEnd)
        var record = PairRecord(hostName: "h")
        record.devicePublicKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        device.pairedHosts[record.hostIdentifier] = record.hostPublicKey
        let serving = Task { await device.serve() }
        defer { serving.cancel() }
        let channel = ControlChannel(transport: FramedTransport(hostEnd))
        await #expect(throws: PairingError.self) {
            _ = try await PairVerify.run(channel, record: record, strictDeviceSignature: true)
        }
    }
}
