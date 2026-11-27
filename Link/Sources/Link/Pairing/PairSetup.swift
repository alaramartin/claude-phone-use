import CryptoKit
import Foundation

/// Pair-setup (`setupManualPairing`): the consent request that shows Trust on the device, SRP-6a
/// with the fixed code "000000" (M1–M4), then the exchange of long-term Ed25519 keys (M5, M6).
public enum PairSetup {
    public static let kind = "setupManualPairing"
    public static let consentPIN = "000000"

    public struct Result {
        public let record: PairRecord
        public let sessionKey: Data
        public let deviceSignatureValid: Bool
        public let deviceInfo: PairValue?
    }

    public static func run(_ channel: ControlChannel, hostName: String, pin: String = consentPIN,
                           identity: PairRecord? = nil, log: (String) -> Void = { _ in }) async throws -> Result
    {
        var record = identity ?? PairRecord(hostName: hostName)

        try await channel.sendPairingData(
            TLV8([(.method, Data([0])), (.state, Data([1]))]).encoded(),
            kind: kind, startNewSession: true, sendingHost: hostName)
        log("pair-setup M1 sent; the device should now show Trust This Computer")

        var m2: TLV8?
        while m2 == nil {
            switch try await channel.receivePairingEvent() {
            case .awaitingUserConsent:
                log("device is waiting for the Trust tap")
            case .data(let tlv):
                if let code = tlv[.error]?.first {
                    let delay = tlv[.retryDelay].map { bytes in bytes.reversed().reduce(0) { $0 << 8 | Int($1) } }
                    throw PairingError.deviceError(code: code, retryDelay: delay)
                }
                m2 = tlv
            case .other(let event):
                log("device event: \(event)")
            }
        }
        log("pair-setup M2: \(m2!)")
        guard let salt = m2![.salt], let serverPublic = m2![.publicKey] else {
            throw PairingError.unexpected("M2 without salt and public key: \(m2!)", nil)
        }

        var srp = SRPClient(password: pin)
        try srp.process(salt: salt, serverPublic: serverPublic)
        try await channel.sendPairingData(
            TLV8([(.state, Data([3])), (.publicKey, srp.publicValue.bytes), (.proof, srp.proof)]).encoded(),
            kind: kind, startNewSession: false, sendingHost: hostName)
        log("pair-setup M3 sent")

        let m4 = try await channel.receivePairingData()
        log("pair-setup M4: \(m4)")
        guard let serverProof = m4[.proof] else { throw PairingError.unexpected("M4 without proof: \(m4)", nil) }
        try srp.verifyServer(proof: serverProof)
        let sessionKey = srp.key

        let encryptKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sessionKey),
            salt: Data("Pair-Setup-Encrypt-Salt".utf8), info: Data("Pair-Setup-Encrypt-Info".utf8), outputByteCount: 32)
        let controllerX = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sessionKey),
            salt: Data("Pair-Setup-Controller-Sign-Salt".utf8), info: Data("Pair-Setup-Controller-Sign-Info".utf8),
            outputByteCount: 32).withUnsafeBytes { Data($0) }

        let identifier = Data(record.hostIdentifier.utf8)
        let hostPublic = record.hostPublicKey
        let signature = try record.signingKey.signature(for: controllerX + identifier + hostPublic)
        let info = OPACK.encode(hostInfo(record: record))
        let m5Inner = TLV8([(.identifier, identifier), (.publicKey, hostPublic), (.signature, signature), (.info, info)]).encoded()
        let m5Sealed = try ChaCha.seal(m5Inner, key: encryptKey, nonce: ChaCha.labelNonce("PS-Msg05"))
        try await channel.sendPairingData(
            TLV8([(.encryptedData, m5Sealed), (.state, Data([5]))]).encoded(),
            kind: kind, startNewSession: false, sendingHost: hostName)
        log("pair-setup M5 sent")

        let m6 = try await channel.receivePairingData()
        log("pair-setup M6: \(m6)")
        guard let m6Sealed = m6[.encryptedData] else { throw PairingError.unexpected("M6 without encrypted data: \(m6)", nil) }
        let m6Inner: TLV8
        do {
            m6Inner = try TLV8.decode(try ChaCha.open(m6Sealed, key: encryptKey, nonce: ChaCha.labelNonce("PS-Msg06")))
        } catch {
            throw PairingError.decryptFailed("pair-setup M6")
        }
        log("pair-setup M6 inner: \(m6Inner)")

        let deviceIdentifier = m6Inner[.identifier] ?? Data()
        let devicePublic = m6Inner[.publicKey] ?? Data()
        let accessoryX = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sessionKey),
            salt: Data("Pair-Setup-Accessory-Sign-Salt".utf8), info: Data("Pair-Setup-Accessory-Sign-Info".utf8),
            outputByteCount: 32).withUnsafeBytes { Data($0) }
        var signatureValid = false
        if let key = try? Curve25519.Signing.PublicKey(rawRepresentation: devicePublic), let deviceSignature = m6Inner[.signature] {
            signatureValid = key.isValidSignature(deviceSignature, for: accessoryX + deviceIdentifier + devicePublic)
        }

        record.deviceIdentifier = String(decoding: deviceIdentifier, as: UTF8.self)
        record.devicePublicKey = devicePublic
        record.deviceInfo = m6Inner[.info]
        channel.keys = StreamKeys(secret: sessionKey)
        return Result(
            record: record, sessionKey: sessionKey, deviceSignatureValid: signatureValid,
            deviceInfo: m6Inner[.info].flatMap { try? OPACK.decode($0) })
    }

    /// What we tell the device about this host. The device keeps it with the pairing and shows the name.
    public static func hostInfo(record: PairRecord) -> PairValue {
        let altIRK = Data(SHA256.hash(data: Data(record.hostIdentifier.utf8) + Data("altIRK".utf8)).prefix(16))
        return [
            "accountID": .string(record.hostIdentifier),
            "altIRK": .data(altIRK),
            "btAddr": "11:22:33:44:55:66",
            "mac": .data(Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66])),
            "model": "computer-model",
            "name": .string(record.hostName),
            "remotepairing_serial_number": "AAAAAAAAAAAA",
        ]
    }
}
