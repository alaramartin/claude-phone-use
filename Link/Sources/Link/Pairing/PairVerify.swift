import CryptoKit
import Foundation

/// The outcome of pair-verify: the X25519 secret that keys the encrypted stream and the tunnel's TLS.
public struct VerifiedSession {
    public let sharedSecret: Data
    public let deviceIdentifier: String?
    /// Whether the device's signature in M2 checked out against the record's device key; nil when
    /// the record has no device key to check with.
    public let deviceSignatureValid: Bool?
}

/// Pair-verify (`verifyManualPairing`), HomeKit style:
/// M1 host X25519 key, M2 device X25519 key and its signed proof, M3 our signed proof, M4 the result.
public enum PairVerify {
    public static let kind = "verifyManualPairing"

    /// With `strictDeviceSignature`, a device signature that does not match the record's device key
    /// stops the exchange; without it the result reports the mismatch and the exchange goes on.
    public static func run(_ channel: ControlChannel, record: PairRecord, strictDeviceSignature: Bool = false,
                           log: (String) -> Void = { _ in }) async throws -> VerifiedSession
    {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let hostPublic = ephemeral.publicKey.rawRepresentation

        try await channel.sendPairingData(
            TLV8([(.state, Data([1])), (.publicKey, hostPublic)]).encoded(),
            kind: kind, startNewSession: true)
        log("pair-verify M1 sent")

        let m2: TLV8
        do {
            m2 = try await channel.receivePairingData()
        } catch let error as PairingError {
            try? await channel.sendPairVerifyFailed()
            throw error
        }
        log("pair-verify M2: \(m2)")
        guard let devicePublic = m2[.publicKey], devicePublic.count == 32 else {
            throw PairingError.unexpected("M2 without a 32-byte public key: \(m2)", nil)
        }

        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: devicePublic))
        let secret = shared.withUnsafeBytes { Data($0) }
        let sessionKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data("Pair-Verify-Encrypt-Salt".utf8),
            info: Data("Pair-Verify-Encrypt-Info".utf8),
            outputByteCount: 32)

        var deviceIdentifier: String?
        var signatureValid: Bool?
        if let sealed = m2[.encryptedData] {
            let inner: TLV8
            do {
                inner = try TLV8.decode(try ChaCha.open(sealed, key: sessionKey, nonce: ChaCha.labelNonce("PV-Msg02")))
            } catch {
                try? await channel.sendPairVerifyFailed()
                throw PairingError.decryptFailed("pair-verify M2")
            }
            deviceIdentifier = inner[.identifier].map { String(decoding: $0, as: UTF8.self) }
            if let devicePublicKey = record.devicePublicKey, let signature = inner[.signature],
               let key = try? Curve25519.Signing.PublicKey(rawRepresentation: devicePublicKey)
            {
                let signed = devicePublic + (inner[.identifier] ?? Data()) + hostPublic
                signatureValid = key.isValidSignature(signature, for: signed)
            }
            log("pair-verify M2 inner: \(inner), device signature valid: \(signatureValid.map { "\($0)" } ?? "unchecked")")
        }
        if signatureValid == false, strictDeviceSignature {
            try? await channel.sendPairVerifyFailed()
            throw PairingError.signatureInvalid("the device's pair-verify signature does not match the pair record")
        }

        let identifier = Data(record.hostIdentifier.utf8)
        let signature = try record.signingKey.signature(for: hostPublic + identifier + devicePublic)
        let inner = TLV8([(.identifier, identifier), (.signature, signature)]).encoded()
        let sealed = try ChaCha.seal(inner, key: sessionKey, nonce: ChaCha.labelNonce("PV-Msg03"))
        try await channel.sendPairingData(
            TLV8([(.state, Data([3])), (.encryptedData, sealed)]).encoded(),
            kind: kind, startNewSession: false)
        log("pair-verify M3 sent")

        let m4: TLV8
        do {
            m4 = try await channel.receivePairingData()
        } catch let error as PairingError {
            try? await channel.sendPairVerifyFailed()
            throw error
        }
        log("pair-verify M4: \(m4)")

        channel.keys = StreamKeys(secret: secret)
        return VerifiedSession(sharedSecret: secret, deviceIdentifier: deviceIdentifier, deviceSignatureValid: signatureValid)
    }
}

/// The encrypted requests that follow pair-verify.
extension ControlChannel {
    public struct Listener {
        public let port: UInt16
        public let raw: PairValue
    }

    /// Asks the device to open a TCP tunnel listener that accepts TLS keyed with `psk`.
    public func createTCPListener(psk: Data, processName: String = "CoreDeviceService") async throws -> Listener {
        let response = try await request([
            "createListener": [
                "key": .string(psk.base64EncodedString()),
                "peerConnectionsInfo": [["owningPID": .int(Int64(ProcessInfo.processInfo.processIdentifier)), "owningProcessName": .string(processName)]],
                "transportProtocolType": "tcp",
            ],
        ])
        guard let port = response.at("createListener", "port")?.integer, port > 0, port <= 65535 else {
            throw PairingError.unexpected("createListener response", response)
        }
        return Listener(port: UInt16(port), raw: response)
    }
}
