import CommonCrypto
import CryptoKit
import Foundation

/// A TLS 1.2 client for pre-shared keys (RFC 4279 plain PSK, no certificates), which is what the
/// device's TCP tunnel listener speaks. It offers the AES-CBC and AES-GCM PSK suites.
public final class TLSPSKStream: ByteStream {
    public enum Suite: UInt16, CaseIterable {
        case pskAES256CBCSHA384 = 0x00AF
        case pskAES128CBCSHA256 = 0x00AE
        case pskAES256GCMSHA384 = 0x00A9
        case pskAES128GCMSHA256 = 0x00A8
        case pskAES256CBCSHA = 0x008D
        case pskAES128CBCSHA = 0x008C

        var isGCM: Bool { self == .pskAES128GCMSHA256 || self == .pskAES256GCMSHA384 }
        var keyLength: Int {
            switch self {
            case .pskAES128CBCSHA, .pskAES128CBCSHA256, .pskAES128GCMSHA256: return 16
            default: return 32
            }
        }
        var macLength: Int {
            switch self {
            case .pskAES128CBCSHA, .pskAES256CBCSHA: return 20
            case .pskAES128CBCSHA256: return 32
            case .pskAES256CBCSHA384: return 48
            case .pskAES128GCMSHA256, .pskAES256GCMSHA384: return 0
            }
        }
        var usesSHA384: Bool { self == .pskAES256CBCSHA384 || self == .pskAES256GCMSHA384 }
    }

    public enum TLSError: Error, CustomStringConvertible {
        case alert(level: UInt8, description: UInt8)
        case unexpected(String)
        case badRecordMAC
        case finishedMismatch
        case unsupportedSuite(UInt16)

        public var description: String {
            switch self {
            case .alert(let level, let code): return "TLS alert level \(level) code \(code) (\(TLSError.name(code)))"
            case .unexpected(let what): return "TLS: \(what)"
            case .badRecordMAC: return "TLS: record failed authentication"
            case .finishedMismatch: return "TLS: the server's Finished did not match"
            case .unsupportedSuite(let suite): return String(format: "TLS: server chose suite 0x%04x", suite)
            }
        }

        static func name(_ code: UInt8) -> String {
            switch code {
            case 0: return "close_notify"
            case 10: return "unexpected_message"
            case 20: return "bad_record_mac"
            case 40: return "handshake_failure"
            case 47: return "illegal_parameter"
            case 51: return "decrypt_error"
            case 70: return "protocol_version"
            case 71: return "insufficient_security"
            case 80: return "internal_error"
            case 115: return "unknown_psk_identity"
            default: return "other"
            }
        }
    }

    private enum ContentType: UInt8 {
        case changeCipherSpec = 20
        case alert = 21
        case handshake = 22
        case applicationData = 23
    }

    private struct Direction {
        var macKey = Data()
        var key = Data()
        var fixedIV = Data()
        var sequence: UInt64 = 0
    }

    public let suite: Suite
    private let inner: ByteStream
    private let reader: StreamReader
    private var writeState: Direction
    private var readState: Direction
    private var readBuffer = Data()
    private var peerClosed = false

    private init(inner: ByteStream, reader: StreamReader, suite: Suite, write: Direction, read: Direction) {
        self.inner = inner
        self.reader = reader
        self.suite = suite
        self.writeState = write
        self.readState = read
    }

    /// Runs the handshake over `stream` and returns the encrypted stream.
    public static func connect(over stream: ByteStream, psk: Data, identity: Data = Data(),
                               suites: [Suite] = Suite.allCases) async throws -> TLSPSKStream
    {
        let reader = StreamReader(stream)
        var transcript = Data()
        let clientRandom = randomBytes(32)

        var hello = Data([0x03, 0x03]) + clientRandom
        hello.append(0)
        appendUInt16(UInt16(suites.count * 2), to: &hello)
        for suite in suites { appendUInt16(suite.rawValue, to: &hello) }
        hello.append(contentsOf: [0x01, 0x00])
        let helloMessage = handshakeMessage(type: 1, body: hello)
        transcript.append(helloMessage)
        try await stream.write(record(.handshake, helloMessage))

        var handshakeBuffer = Data()
        var serverRandom = Data()
        var chosen: Suite?
        var sawDone = false
        while !sawDone {
            let (type, payload) = try await readRecord(reader)
            if type == ContentType.alert.rawValue {
                throw TLSError.alert(level: payload.first ?? 0, description: payload.count > 1 ? payload[payload.startIndex + 1] : 0)
            }
            guard type == ContentType.handshake.rawValue else { throw TLSError.unexpected("record type \(type) during handshake") }
            handshakeBuffer.append(payload)
            while let (messageType, message) = takeHandshakeMessage(&handshakeBuffer) {
                transcript.append(message)
                let body = message.dropFirst(4)
                switch messageType {
                case 2:
                    let bytes = [UInt8](body)
                    guard bytes.count >= 38 else { throw TLSError.unexpected("short ServerHello") }
                    guard bytes[0] == 3, bytes[1] == 3 else { throw TLSError.unexpected("server version \(bytes[0]).\(bytes[1])") }
                    serverRandom = Data(bytes[2..<34])
                    let sessionLength = Int(bytes[34])
                    guard bytes.count >= 35 + sessionLength + 3 else { throw TLSError.unexpected("short ServerHello") }
                    let raw = UInt16(bytes[35 + sessionLength]) << 8 | UInt16(bytes[36 + sessionLength])
                    guard let suite = Suite(rawValue: raw), suites.contains(suite) else { throw TLSError.unsupportedSuite(raw) }
                    chosen = suite
                case 12:
                    break
                case 14:
                    sawDone = true
                default:
                    throw TLSError.unexpected("handshake message \(messageType) before ServerHelloDone")
                }
            }
        }
        guard let suite = chosen else { throw TLSError.unexpected("no ServerHello") }

        var exchange = Data()
        appendUInt16(UInt16(identity.count), to: &exchange)
        exchange.append(identity)
        let exchangeMessage = handshakeMessage(type: 16, body: exchange)
        transcript.append(exchangeMessage)

        var premaster = Data()
        appendUInt16(UInt16(psk.count), to: &premaster)
        premaster.append(Data(count: psk.count))
        appendUInt16(UInt16(psk.count), to: &premaster)
        premaster.append(psk)
        let master = prf(suite, secret: premaster, label: "master secret", seed: clientRandom + serverRandom, length: 48)
        let block = prf(suite, secret: master, label: "key expansion", seed: serverRandom + clientRandom,
                        length: 2 * suite.macLength + 2 * suite.keyLength + (suite.isGCM ? 8 : 0))
        var offset = 0
        func take(_ count: Int) -> Data {
            defer { offset += count }
            return block.subdata(in: offset..<(offset + count))
        }
        var client = Direction()
        var server = Direction()
        client.macKey = take(suite.macLength)
        server.macKey = take(suite.macLength)
        client.key = take(suite.keyLength)
        server.key = take(suite.keyLength)
        if suite.isGCM {
            client.fixedIV = take(4)
            server.fixedIV = take(4)
        }

        let tls = TLSPSKStream(inner: stream, reader: reader, suite: suite, write: client, read: server)
        let clientVerify = prf(suite, secret: master, label: "client finished", seed: transcriptHash(suite, transcript), length: 12)
        let finished = handshakeMessage(type: 20, body: clientVerify)
        var flight = record(.handshake, exchangeMessage)
        flight.append(record(.changeCipherSpec, Data([1])))
        flight.append(try tls.sealRecord(.handshake, finished))
        try await stream.write(flight)
        transcript.append(finished)

        let expectedVerify = prf(suite, secret: master, label: "server finished", seed: transcriptHash(suite, transcript), length: 12)
        var sawChange = false
        while true {
            let (type, payload) = try await readRecord(reader)
            if type == ContentType.alert.rawValue {
                if sawChange, let opened = try? tls.openRecord(type, payload) {
                    throw TLSError.alert(level: opened.first ?? 0, description: opened.count > 1 ? opened[opened.startIndex + 1] : 0)
                }
                throw TLSError.alert(level: payload.first ?? 0, description: payload.count > 1 ? payload[payload.startIndex + 1] : 0)
            }
            if type == ContentType.changeCipherSpec.rawValue {
                sawChange = true
                continue
            }
            guard sawChange, type == ContentType.handshake.rawValue else {
                throw TLSError.unexpected("record type \(type) while waiting for the server's Finished")
            }
            let opened = try tls.openRecord(type, payload)
            guard opened.count == 16, opened.first == 20, opened.suffix(12) == expectedVerify else { throw TLSError.finishedMismatch }
            return tls
        }
    }

    // MARK: ByteStream

    public func readSome(max: Int) async throws -> Data {
        while readBuffer.isEmpty {
            if peerClosed { return Data() }
            let (type, payload): (UInt8, Data)
            do {
                (type, payload) = try await TLSPSKStream.readRecord(reader)
            } catch StreamError.closed {
                peerClosed = true
                return Data()
            }
            let opened = try openRecord(type, payload)
            switch type {
            case ContentType.applicationData.rawValue:
                readBuffer.append(opened)
            case ContentType.alert.rawValue:
                if opened.count >= 2, opened[opened.startIndex + 1] == 0 {
                    peerClosed = true
                } else {
                    throw TLSError.alert(level: opened.first ?? 0, description: opened.count > 1 ? opened[opened.startIndex + 1] : 0)
                }
            default:
                break
            }
        }
        let out = Data(readBuffer.prefix(max))
        readBuffer = Data(readBuffer.dropFirst(out.count))
        return out
    }

    public func write(_ data: Data) async throws {
        var out = Data()
        var offset = 0
        while offset < data.count {
            let count = min(16384, data.count - offset)
            out.append(try sealRecord(.applicationData, data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + count))))
            offset += count
        }
        if !out.isEmpty { try await inner.write(out) }
    }

    public func close() {
        if let alert = try? sealRecord(.alert, Data([1, 0])) {
            let inner = self.inner
            Task { try? await inner.write(alert); inner.close() }
        } else {
            inner.close()
        }
    }

    // MARK: Records

    private func sealRecord(_ type: ContentType, _ plaintext: Data) throws -> Data {
        var state = writeState
        defer { writeState = state }
        let sequence = state.sequence
        state.sequence += 1
        if suite.isGCM {
            var explicit = Data()
            TLSPSKStream.appendUInt64(sequence, to: &explicit)
            let aad = TLSPSKStream.additionalData(sequence: sequence, type: type.rawValue, length: plaintext.count)
            let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: state.key),
                                       nonce: AES.GCM.Nonce(data: state.fixedIV + explicit), authenticating: aad)
            return TLSPSKStream.record(type, explicit + box.ciphertext + box.tag)
        }
        let mac = TLSPSKStream.recordMAC(suite, key: state.macKey, sequence: sequence, type: type.rawValue, content: plaintext)
        var padded = plaintext + mac
        let padding = (16 - (padded.count + 1) % 16) % 16
        padded.append(Data(repeating: UInt8(padding), count: padding + 1))
        let iv = randomBytes(16)
        let encrypted = try aesCBC(encrypt: true, key: state.key, iv: iv, data: padded)
        return TLSPSKStream.record(type, iv + encrypted)
    }

    private func openRecord(_ type: UInt8, _ payload: Data) throws -> Data {
        var state = readState
        let sequence = state.sequence
        state.sequence += 1
        defer { readState = state }
        if suite.isGCM {
            guard payload.count >= 24 else { throw TLSError.badRecordMAC }
            let explicit = payload.prefix(8)
            let body = payload.dropFirst(8)
            let ciphertext = body.prefix(body.count - 16)
            let tag = body.suffix(16)
            let aad = TLSPSKStream.additionalData(sequence: sequence, type: type, length: ciphertext.count)
            do {
                let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: state.fixedIV + explicit), ciphertext: ciphertext, tag: tag)
                return try AES.GCM.open(box, using: SymmetricKey(data: state.key), authenticating: aad)
            } catch {
                throw TLSError.badRecordMAC
            }
        }
        guard payload.count >= 32, payload.count % 16 == 0 else { throw TLSError.badRecordMAC }
        let decrypted = try aesCBC(encrypt: false, key: state.key, iv: Data(payload.prefix(16)), data: Data(payload.dropFirst(16)))
        let bytes = [UInt8](decrypted)
        let padding = Int(bytes.last!)
        guard padding + 1 + suite.macLength <= bytes.count else { throw TLSError.badRecordMAC }
        var paddingGood = true
        for byte in bytes[(bytes.count - padding - 1)...] where byte != UInt8(padding) { paddingGood = false }
        let contentEnd = bytes.count - padding - 1 - suite.macLength
        let content = Data(bytes[0..<contentEnd])
        let mac = Data(bytes[contentEnd..<(contentEnd + suite.macLength)])
        let expected = TLSPSKStream.recordMAC(suite, key: state.macKey, sequence: sequence, type: type, content: content)
        guard paddingGood, mac == expected else { throw TLSError.badRecordMAC }
        return content
    }

    private static func readRecord(_ reader: StreamReader) async throws -> (UInt8, Data) {
        let header = [UInt8](try await reader.read(exactly: 5))
        let length = Int(header[3]) << 8 | Int(header[4])
        guard length <= 16384 + 2048 else { throw TLSError.unexpected("record of \(length) bytes") }
        return (header[0], try await reader.read(exactly: length))
    }

    private static func record(_ type: ContentType, _ payload: Data) -> Data {
        var out = Data([type.rawValue, 0x03, 0x03])
        appendUInt16(UInt16(payload.count), to: &out)
        out.append(payload)
        return out
    }

    private static func handshakeMessage(type: UInt8, body: Data) -> Data {
        var out = Data([type, UInt8((body.count >> 16) & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)])
        out.append(body)
        return out
    }

    private static func takeHandshakeMessage(_ buffer: inout Data) -> (UInt8, Data)? {
        guard buffer.count >= 4 else { return nil }
        let bytes = [UInt8](buffer.prefix(4))
        let length = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard buffer.count >= 4 + length else { return nil }
        let message = Data(buffer.prefix(4 + length))
        buffer = Data(buffer.dropFirst(4 + length))
        return (bytes[0], message)
    }

    private static func additionalData(sequence: UInt64, type: UInt8, length: Int) -> Data {
        var out = Data()
        appendUInt64(sequence, to: &out)
        out.append(contentsOf: [type, 0x03, 0x03])
        appendUInt16(UInt16(length), to: &out)
        return out
    }

    private static func recordMAC(_ suite: Suite, key: Data, sequence: UInt64, type: UInt8, content: Data) -> Data {
        let input = additionalData(sequence: sequence, type: type, length: content.count) + content
        let symmetric = SymmetricKey(data: key)
        switch suite.macLength {
        case 20: return Data(HMAC<Insecure.SHA1>.authenticationCode(for: input, using: symmetric))
        case 32: return Data(HMAC<SHA256>.authenticationCode(for: input, using: symmetric))
        default: return Data(HMAC<SHA384>.authenticationCode(for: input, using: symmetric))
        }
    }

    private static func transcriptHash(_ suite: Suite, _ transcript: Data) -> Data {
        suite.usesSHA384 ? Data(SHA384.hash(data: transcript)) : Data(SHA256.hash(data: transcript))
    }

    /// The TLS 1.2 PRF: P_SHA256, or P_SHA384 for the SHA-384 suites.
    static func prf(_ suite: Suite, secret: Data, label: String, seed: Data, length: Int) -> Data {
        suite.usesSHA384
            ? pHash(SHA384.self, secret: secret, seed: Data(label.utf8) + seed, length: length)
            : pHash(SHA256.self, secret: secret, seed: Data(label.utf8) + seed, length: length)
    }

    static func pHash<H: HashFunction>(_ hash: H.Type, secret: Data, seed: Data, length: Int) -> Data {
        let key = SymmetricKey(data: secret)
        var a = Data(HMAC<H>.authenticationCode(for: seed, using: key))
        var out = Data()
        while out.count < length {
            out.append(Data(HMAC<H>.authenticationCode(for: a + seed, using: key)))
            a = Data(HMAC<H>.authenticationCode(for: a, using: key))
        }
        return out.prefix(length)
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value >> 8))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt64(_ value: UInt64, to data: inout Data) {
        for index in stride(from: 56, through: 0, by: -8) { data.append(UInt8(truncatingIfNeeded: value >> UInt64(index))) }
    }
}

func aesCBC(encrypt: Bool, key: Data, iv: Data, data: Data) throws -> Data {
    var out = Data(count: data.count + kCCBlockSizeAES128)
    var moved = 0
    let outCapacity = out.count
    let status = out.withUnsafeMutableBytes { outBytes in
        data.withUnsafeBytes { dataBytes in
            key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                            dataBytes.baseAddress, data.count, outBytes.baseAddress, outCapacity, &moved)
                }
            }
        }
    }
    guard status == kCCSuccess else { throw TLSPSKStream.TLSError.unexpected("AES-CBC status \(status)") }
    return out.prefix(moved)
}
