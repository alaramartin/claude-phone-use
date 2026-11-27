import CryptoKit
import Foundation
@testable import Link

/// The device's side of remote pairing, written from the HomeKit pairing description, for tests.
final class FakePairingDevice {
    let channel: ControlChannel
    let identifier = "00008140-FAKE0000DEVICE00"
    let signingKey = Curve25519.Signing.PrivateKey()
    var pairedHosts: [String: Data] = [:]
    var listenerPort: Int64 = 50123
    var lastListenerKey: String?
    var consentEvents = true

    private var srp: SRPServer?
    private var setupKey: SymmetricKey?
    private var sessionKey = Data()
    private var verifyEphemeral: Curve25519.KeyAgreement.PrivateKey?
    private var verifyHostPublic = Data()
    private var verifySecret = Data()

    init(stream: ByteStream) {
        channel = ControlChannel(transport: FramedTransport(stream), originatedBy: "device")
    }

    /// Answers messages until the host closes the stream.
    func serve() async {
        while true {
            let message: ControlMessage
            do {
                message = try await channel.receive()
            } catch {
                return
            }
            do {
                switch message {
                case .plain(let body):
                    try await handlePlain(body)
                case .encrypted(let body):
                    try await handleEncrypted(body)
                case .other:
                    break
                }
            } catch {
                return
            }
        }
    }

    private func handlePlain(_ body: PairValue) async throws {
        if body.at("request", "_0", "handshake") != nil {
            try await channel.sendPlain(["response": ["_1": ["handshake": ["_0": [
                "wireProtocolVersion": 26,
                "minimumSupportedWireProtocolVersion": 8,
                "peerDeviceInfo": ["identifier": .string(identifier), "name": "Fake iPhone", "model": "iPhone17,1"],
                "deviceOptions": ["allowsPairSetup": true, "allowsIncomingTunnelConnections": true],
            ]]]]])
            return
        }
        guard let pairing = body.at("event", "_0", "pairingData", "_0"),
              let data = pairing["data"]?.bytes, let kind = pairing["kind"]?.string
        else { return }
        let tlv = try TLV8.decode(data)
        if kind == "setupManualPairing" {
            try await setup(tlv)
        } else if kind == "verifyManualPairing" {
            try await verify(tlv)
        }
    }

    private func sendTLV(_ tlv: TLV8) async throws {
        try await channel.sendPlain(["event": ["_0": ["pairingData": ["_0": ["data": .data(tlv.encoded())]]]]])
    }

    private func setup(_ tlv: TLV8) async throws {
        switch tlv[.state]?.first {
        case 1:
            if consentEvents {
                try await channel.sendPlain(["event": ["_0": ["awaitingUserConsent": ["_0": [:]]]]])
            }
            let salt = randomBytes(16)
            let server = SRPServer(password: PairSetup.consentPIN, salt: salt)
            srp = server
            try await sendTLV(TLV8([(.state, Data([2])), (.salt, salt), (.publicKey, server.publicValue.bytes)]))
        case 3:
            guard var server = srp, let clientPublic = tlv[.publicKey], let proof = tlv[.proof] else { return }
            try server.process(clientPublic: clientPublic)
            do {
                try server.verifyClient(proof: proof)
            } catch {
                try await sendTLV(TLV8([(.state, Data([4])), (.error, Data([2]))]))
                return
            }
            srp = server
            sessionKey = server.key
            setupKey = HKDF<SHA512>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: server.key),
                salt: Data("Pair-Setup-Encrypt-Salt".utf8), info: Data("Pair-Setup-Encrypt-Info".utf8), outputByteCount: 32)
            try await sendTLV(TLV8([(.state, Data([4])), (.proof, server.proof)]))
        case 5:
            guard let setupKey, let sealed = tlv[.encryptedData] else { return }
            let inner = try TLV8.decode(try ChaCha.open(sealed, key: setupKey, nonce: ChaCha.labelNonce("PS-Msg05")))
            let hostID = inner[.identifier] ?? Data()
            let hostKey = inner[.publicKey] ?? Data()
            let controllerX = derive(sessionKey, "Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info")
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: hostKey)
            guard key.isValidSignature(inner[.signature] ?? Data(), for: controllerX + hostID + hostKey) else {
                try await sendTLV(TLV8([(.state, Data([6])), (.error, Data([2]))]))
                return
            }
            _ = try OPACK.decode(inner[.info] ?? Data())
            pairedHosts[String(decoding: hostID, as: UTF8.self)] = hostKey

            let accessoryX = derive(sessionKey, "Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info")
            let deviceID = Data(identifier.utf8)
            let devicePublic = signingKey.publicKey.rawRepresentation
            let signature = try signingKey.signature(for: accessoryX + deviceID + devicePublic)
            let info = OPACK.encode(["altIRK": .data(Data(repeating: 0xA5, count: 16)), "name": "Fake iPhone", "model": "iPhone17,1"])
            let reply = TLV8([(.identifier, deviceID), (.publicKey, devicePublic), (.signature, signature), (.info, info)]).encoded()
            let sealedReply = try ChaCha.seal(reply, key: setupKey, nonce: ChaCha.labelNonce("PS-Msg06"))
            try await sendTLV(TLV8([(.state, Data([6])), (.encryptedData, sealedReply)]))
        default:
            break
        }
    }

    private func verify(_ tlv: TLV8) async throws {
        switch tlv[.state]?.first {
        case 1:
            guard let hostPublic = tlv[.publicKey] else { return }
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            verifyEphemeral = ephemeral
            verifyHostPublic = hostPublic
            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostPublic))
            verifySecret = shared.withUnsafeBytes { Data($0) }
            let devicePublic = ephemeral.publicKey.rawRepresentation
            let deviceID = Data(identifier.utf8)
            let signature = try signingKey.signature(for: devicePublic + deviceID + hostPublic)
            let inner = TLV8([(.identifier, deviceID), (.signature, signature)]).encoded()
            let sealed = try ChaCha.seal(inner, key: verifyKey, nonce: ChaCha.labelNonce("PV-Msg02"))
            try await sendTLV(TLV8([(.state, Data([2])), (.publicKey, devicePublic), (.encryptedData, sealed)]))
        case 3:
            guard let ephemeral = verifyEphemeral, let sealed = tlv[.encryptedData] else { return }
            let inner = try TLV8.decode(try ChaCha.open(sealed, key: verifyKey, nonce: ChaCha.labelNonce("PV-Msg03")))
            let hostID = String(decoding: inner[.identifier] ?? Data(), as: UTF8.self)
            guard let hostKey = pairedHosts[hostID],
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: hostKey),
                  key.isValidSignature(inner[.signature] ?? Data(),
                                       for: verifyHostPublic + Data(hostID.utf8) + ephemeral.publicKey.rawRepresentation)
            else {
                try await sendTLV(TLV8([(.state, Data([4])), (.error, Data([2]))]))
                return
            }
            try await sendTLV(TLV8([(.state, Data([4]))]))
            channel.keys = StreamKeys(secret: verifySecret, asDevice: true)
        default:
            break
        }
    }

    private var verifyKey: SymmetricKey {
        HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: verifySecret),
            salt: Data("Pair-Verify-Encrypt-Salt".utf8), info: Data("Pair-Verify-Encrypt-Info".utf8), outputByteCount: 32)
    }

    private func handleEncrypted(_ body: PairValue) async throws {
        if let listener = body.at("request", "_0", "createListener") {
            lastListenerKey = listener["key"]?.string
            try await channel.sendEncrypted(["response": ["_1": ["createListener": ["port": .int(listenerPort)]]]])
        }
    }

    private func derive(_ secret: Data, _ salt: String, _ info: String) -> Data {
        HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), salt: Data(salt.utf8), info: Data(info.utf8), outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
    }
}
