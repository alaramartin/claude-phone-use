import CryptoKit
import Foundation

/// Carries remote pairing envelopes. The network service frames them as JSON; the untrusted tunnel
/// service over USB carries them as XPC dictionaries.
public protocol ControlTransport: AnyObject {
    func send(_ envelope: PairValue) async throws
    func receive() async throws -> PairValue
    func close()
}

/// `RPPairing` (9 bytes), a big-endian UInt16 length, then UTF-8 JSON.
public enum RPPairingFrame {
    public static let magic = Data("RPPairing".utf8)

    public static func encode(_ body: Data) throws -> Data {
        guard body.count <= Int(UInt16.max) else { throw PairingError.frameTooLarge(body.count) }
        var out = magic
        out.append(UInt8(body.count >> 8))
        out.append(UInt8(body.count & 0xFF))
        out.append(body)
        return out
    }

    public static func read(from reader: StreamReader) async throws -> Data {
        let header = try await reader.read(exactly: magic.count + 2)
        guard header.prefix(magic.count) == magic else { throw PairingError.badMagic(header.prefix(magic.count).hex) }
        let length = Int(header[header.startIndex + magic.count]) << 8 | Int(header[header.startIndex + magic.count + 1])
        return try await reader.read(exactly: length)
    }
}

/// The JSON framing over a byte stream, as spoken by the `_remotepairing._tcp` service.
public final class FramedTransport: ControlTransport {
    public let stream: ByteStream
    private let reader: StreamReader
    public var log: ((String) -> Void)?

    public init(_ stream: ByteStream) {
        self.stream = stream
        self.reader = StreamReader(stream)
    }

    public func send(_ envelope: PairValue) async throws {
        let body = try envelope.jsonData()
        log?("-> \(String(decoding: body, as: UTF8.self))")
        try await stream.write(try RPPairingFrame.encode(body))
    }

    public func receive() async throws -> PairValue {
        let body = try await RPPairingFrame.read(from: reader)
        log?("<- \(String(decoding: body, as: UTF8.self))")
        return try PairValue.fromJSON(body)
    }

    public func close() {
        stream.close()
    }
}

public enum PairingError: Error, CustomStringConvertible {
    case frameTooLarge(Int)
    case badMagic(String)
    case unexpected(String, PairValue?)
    case rejected(String)
    case deviceError(code: UInt8, retryDelay: Int?)
    case decryptFailed(String)
    case signatureInvalid(String)
    case notEncrypted

    public var description: String {
        switch self {
        case .frameTooLarge(let size): return "frame of \(size) bytes is too large"
        case .badMagic(let hex): return "bad frame magic \(hex)"
        case .unexpected(let what, let value): return "unexpected message (\(what)): \(value?.description ?? "none")"
        case .rejected(let why): return "pairing rejected: \(why)"
        case .deviceError(let code, let delay):
            return "device sent TLV error \(code) (\(PairingError.name(ofTLVError: code)))" + (delay.map { ", retry in \($0) s" } ?? "")
        case .decryptFailed(let what): return "could not decrypt \(what)"
        case .signatureInvalid(let what): return "signature check failed: \(what)"
        case .notEncrypted: return "the channel has no session keys yet"
        }
    }

    public static func name(ofTLVError code: UInt8) -> String {
        switch code {
        case 1: return "unknown"
        case 2: return "authentication"
        case 3: return "backoff"
        case 4: return "max peers"
        case 5: return "max tries"
        case 6: return "unavailable"
        case 7: return "busy"
        default: return "code \(code)"
        }
    }
}

/// What the device said about itself in reply to the handshake.
public struct HandshakeReply {
    public let raw: PairValue
    public var wireProtocolVersion: Int64? { raw["wireProtocolVersion"]?.integer }
    public var minimumSupportedWireProtocolVersion: Int64? { raw["minimumSupportedWireProtocolVersion"]?.integer }
    public var deviceOptions: [String: PairValue] { raw["deviceOptions"]?.dictionary ?? [:] }
    public var peerDeviceInfo: PairValue? { raw["peerDeviceInfo"] }
    public var deviceIdentifier: String? { raw.at("peerDeviceInfo", "identifier")?.string }
    public var deviceName: String? { raw.at("peerDeviceInfo", "name")?.string }
    public var deviceModel: String? { raw.at("peerDeviceInfo", "model")?.string }
}

/// Session keys for the encrypted stream: HKDF-SHA512 with no salt over the pairing secret,
/// "ClientEncrypt-main" for what the host sends and "ServerEncrypt-main" for what the device sends.
/// Each direction counts its messages; the nonce is the count as 8 little-endian bytes, then 4 zero bytes.
public struct StreamKeys {
    public let sendKey: SymmetricKey
    public let receiveKey: SymmetricKey
    public var sent: UInt64 = 0
    public var received: UInt64 = 0

    /// Keys for the host's side, or the device's side with `asDevice`.
    public init(secret: Data, asDevice: Bool = false) {
        let client = HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), info: Data("ClientEncrypt-main".utf8), outputByteCount: 32)
        let server = HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), info: Data("ServerEncrypt-main".utf8), outputByteCount: 32)
        sendKey = asDevice ? server : client
        receiveKey = asDevice ? client : server
    }

    public static func nonce(_ counter: UInt64) -> Data {
        var out = Data()
        for index in 0..<8 { out.append(UInt8(truncatingIfNeeded: counter >> (8 * UInt64(index)))) }
        out.append(contentsOf: [0, 0, 0, 0])
        return out
    }
}

public enum ChaCha {
    public static func seal(_ plaintext: Data, key: SymmetricKey, nonce: Data, aad: Data = Data()) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: aad)
        return box.ciphertext + box.tag
    }

    public static func open(_ sealed: Data, key: SymmetricKey, nonce: Data, aad: Data = Data()) throws -> Data {
        guard sealed.count >= 16 else { throw PairingError.decryptFailed("message of \(sealed.count) bytes") }
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonce),
            ciphertext: sealed.prefix(sealed.count - 16),
            tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: key, authenticating: aad)
    }

    /// The pairing messages use nonces made of four zero bytes and an 8-byte label such as "PV-Msg03".
    public static func labelNonce(_ label: String) -> Data {
        Data([0, 0, 0, 0]) + Data(label.utf8)
    }
}

/// One message from the device, with the envelope taken off.
public enum ControlMessage {
    case plain(PairValue)
    case encrypted(PairValue)
    case other(PairValue)
}

/// The remote pairing control channel: sequence-numbered envelopes, plain or stream-encrypted,
/// each holding a request, a response or an event.
public final class ControlChannel {
    public let transport: ControlTransport
    public let originatedBy: String
    public private(set) var sequenceNumber: UInt64 = 0
    public var keys: StreamKeys?
    /// Envelopes as the XPC transport wants them: the sequence number as an unsigned integer.
    public var unsignedSequenceNumbers = false

    public init(transport: ControlTransport, originatedBy: String = "host") {
        self.transport = transport
        self.originatedBy = originatedBy
    }

    private func envelope(_ message: PairValue) -> PairValue {
        let sequence: PairValue = unsignedSequenceNumbers ? .uint(sequenceNumber) : .int(Int64(sequenceNumber))
        return ["message": message, "originatedBy": .string(originatedBy), "sequenceNumber": sequence]
    }

    public func sendPlain(_ body: PairValue) async throws {
        try await transport.send(envelope(["plain": ["_0": body]]))
        sequenceNumber += 1
    }

    public func sendEncrypted(_ body: PairValue) async throws {
        guard var keys else { throw PairingError.notEncrypted }
        let sealed = try ChaCha.seal(try body.jsonData(), key: keys.sendKey, nonce: StreamKeys.nonce(keys.sent))
        keys.sent += 1
        self.keys = keys
        try await transport.send(envelope(["streamEncrypted": ["_0": .data(sealed)]]))
        sequenceNumber += 1
    }

    public func receive() async throws -> ControlMessage {
        let envelope = try await transport.receive()
        if let plain = envelope.at("message", "plain", "_0") {
            return .plain(plain)
        }
        if let sealed = envelope.at("message", "streamEncrypted", "_0")?.bytes {
            guard var keys else { throw PairingError.notEncrypted }
            let opened: Data
            do {
                opened = try ChaCha.open(sealed, key: keys.receiveKey, nonce: StreamKeys.nonce(keys.received))
            } catch {
                throw PairingError.decryptFailed("stream message \(keys.received)")
            }
            keys.received += 1
            self.keys = keys
            return .encrypted(try PairValue.fromJSON(opened))
        }
        return .other(envelope)
    }

    /// Waits for the next plain message, skipping anything else.
    public func receivePlain() async throws -> PairValue {
        while true {
            if case .plain(let body) = try await receive() { return body }
        }
    }

    // MARK: Messages

    public static let hostWireProtocolVersion: Int64 = 19

    public func handshake(wireProtocolVersion: Int64 = hostWireProtocolVersion) async throws -> HandshakeReply {
        try await sendPlain([
            "request": ["_0": ["handshake": ["_0": [
                "hostOptions": ["attemptPairVerify": true],
                "wireProtocolVersion": .int(wireProtocolVersion),
            ]]]],
        ])
        let reply = try await receivePlain()
        guard let body = reply.at("response", "_1", "handshake", "_0") else {
            throw PairingError.unexpected("handshake response", reply)
        }
        return HandshakeReply(raw: body)
    }

    public func sendPairingData(_ data: Data, kind: String, startNewSession: Bool, sendingHost: String? = nil) async throws {
        var body: [String: PairValue] = ["data": .data(data), "kind": .string(kind), "startNewSession": .bool(startNewSession)]
        if let sendingHost { body["sendingHost"] = .string(sendingHost) }
        try await sendPlain(["event": ["_0": ["pairingData": ["_0": .dict(body)]]]])
    }

    /// Waits for the device's next pairing event. Returns the TLV data, or the other event's body when
    /// it is not pairing data (for example `awaitingUserConsent`).
    public func receivePairingEvent() async throws -> PairingEvent {
        while true {
            let body = try await receivePlain()
            guard let event = body.at("event", "_0")?.dictionary else { continue }
            if let data = event["pairingData"]?.at("_0", "data")?.bytes {
                return .data(try TLV8.decode(data))
            }
            if let rejection = event["pairingRejectedWithError"] {
                let text = rejection.at("wrappedError", "userInfo", "NSLocalizedDescription")?.string ?? rejection.description
                throw PairingError.rejected(text)
            }
            if event["awaitingUserConsent"] != nil {
                return .awaitingUserConsent
            }
            return .other(.dict(event))
        }
    }

    public enum PairingEvent {
        case data(TLV8)
        case awaitingUserConsent
        case other(PairValue)
    }

    public func receivePairingData() async throws -> TLV8 {
        while true {
            switch try await receivePairingEvent() {
            case .data(let tlv):
                if let code = tlv[.error]?.first {
                    let delay = tlv[.retryDelay].map { bytes in bytes.reversed().reduce(0) { $0 << 8 | Int($1) } }
                    throw PairingError.deviceError(code: code, retryDelay: delay)
                }
                return tlv
            case .awaitingUserConsent, .other:
                continue
            }
        }
    }

    public func sendPairVerifyFailed() async throws {
        try await sendPlain(["event": ["_0": ["pairVerifyFailed": [:]]]])
    }

    /// Sends an encrypted request and returns the body of its response (`response._1`).
    public func request(_ body: PairValue) async throws -> PairValue {
        try await sendEncrypted(["request": ["_0": body]])
        while true {
            if case .encrypted(let reply) = try await receive() {
                if let response = reply.at("response", "_1") {
                    if let failure = response.at("errorExtended", "_0", "userInfo", "NSLocalizedDescription")?.string {
                        throw PairingError.rejected(failure)
                    }
                    return response
                }
                throw PairingError.unexpected("encrypted response", reply)
            }
        }
    }

    public func close() {
        transport.close()
    }
}
