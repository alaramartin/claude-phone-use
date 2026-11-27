import CryptoKit
import Foundation
import Testing
@testable import Link

/// The TLS PSK client against OpenSSL's own server, one run per suite.
@Suite(.serialized) struct TLSPSKTests {
    static let openssl = ["/opt/homebrew/bin/openssl", "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/bin/openssl"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static let cases: [(TLSPSKStream.Suite, String)] = [
        (.pskAES256CBCSHA384, "PSK-AES256-CBC-SHA384"),
        (.pskAES128CBCSHA256, "PSK-AES128-CBC-SHA256"),
        (.pskAES256GCMSHA384, "PSK-AES256-GCM-SHA384"),
        (.pskAES128GCMSHA256, "PSK-AES128-GCM-SHA256"),
        (.pskAES256CBCSHA, "PSK-AES256-CBC-SHA"),
        (.pskAES128CBCSHA, "PSK-AES128-CBC-SHA"),
    ]

    @Test(arguments: 0..<6) func againstOpenSSL(index: Int) async throws {
        guard let openssl = Self.openssl else {
            Issue.record("no OpenSSL with s_server on this Mac")
            return
        }
        let (suite, name) = Self.cases[index]
        let psk = randomBytes(32)
        let port = UInt16(47100 + index)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: openssl)
        server.arguments = ["s_server", "-psk", psk.hex, "-nocert", "-tls1_2", "-cipher", name,
                            "-accept", "\(port)", "-rev", "-naccept", "1", "-quiet"]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }

        var socket: SocketStream?
        for _ in 0..<40 {
            socket = try? await SocketStream.connect(host: "127.0.0.1", port: port, timeout: 1)
            if socket != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let socket else {
            Issue.record("could not reach s_server on \(port)")
            return
        }
        let tls = try await withTimeout(5, "TLS handshake") {
            try await TLSPSKStream.connect(over: socket, psk: psk, suites: [suite])
        }
        #expect(tls.suite == suite)
        let line = String(repeating: "pairing tunnel ", count: 200) + "end"
        try await tls.write(Data((line + "\n").utf8))
        let reader = StreamReader(tls)
        var reply = Data()
        while !reply.contains(UInt8(ascii: "\n")) {
            let more = try await withTimeout(5, "reply") { try await reader.readSome(max: 65536) }
            if more.isEmpty { break }
            reply.append(more)
        }
        let text = String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text == String(line.reversed()))
        tls.close()
    }

    @Test func wrongKeyIsRefused() async throws {
        guard let openssl = Self.openssl else {
            Issue.record("no OpenSSL with s_server on this Mac")
            return
        }
        let port: UInt16 = 47120
        let server = Process()
        server.executableURL = URL(fileURLWithPath: openssl)
        server.arguments = ["s_server", "-psk", randomBytes(32).hex, "-nocert", "-tls1_2", "-cipher", "PSK",
                            "-accept", "\(port)", "-rev", "-naccept", "1", "-quiet"]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }
        var socket: SocketStream?
        for _ in 0..<40 {
            socket = try? await SocketStream.connect(host: "127.0.0.1", port: port, timeout: 1)
            if socket != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let socket else {
            Issue.record("could not reach s_server")
            return
        }
        await #expect(throws: (any Error).self) {
            _ = try await withTimeout(5, "TLS handshake") {
                try await TLSPSKStream.connect(over: socket, psk: randomBytes(32))
            }
        }
    }

    @Test func prfMatchesKnownVector() {
        // The widely used TLS 1.2 PRF-SHA256 test vector (secret, label "test label", seed, 100 bytes).
        let secret = Data(hex: "9bbe436ba940f017b17652849a71db35")!
        let seed = Data(hex: "a0ba9f936cda311827a6f796ffd5198c")!
        let out = TLSPSKStream.pHash(SHA256.self, secret: secret, seed: Data("test label".utf8) + seed, length: 100)
        #expect(out.prefix(16).hex == "e3f229ba727be17b8d122620557cd453")
    }
}
