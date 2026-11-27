import Foundation
import Testing
@testable import Link

func hex(_ s: String) -> Data {
    let digits = s.filter(\.isHexDigit)
    var out = Data()
    var i = digits.startIndex
    while i < digits.endIndex {
        let j = digits.index(i, offsetBy: 2)
        out.append(UInt8(digits[i..<j], radix: 16)!)
        i = j
    }
    return out
}

func hexString(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

@Suite struct XPCObjectEncoding {
    @Test func string() {
        #expect(XPCCoding.encode("hi") == hex("00900000 03000000 68690000"))
        #expect(XPCCoding.encode("abc") == hex("00900000 04000000 61626300"))
        #expect(XPCCoding.encode("") == hex("00900000 01000000 00000000"))
    }

    @Test func scalars() {
        #expect(XPCCoding.encode(.null) == hex("00100000"))
        #expect(XPCCoding.encode(true) == hex("00200000 01000000"))
        #expect(XPCCoding.encode(false) == hex("00200000 00000000"))
        #expect(XPCCoding.encode(.int64(-1)) == hex("00300000 ffffffffffffffff"))
        #expect(XPCCoding.encode(.uint64(0x0100_0000_0000_0006)) == hex("00400000 0600000000000001"))
        #expect(XPCCoding.encode(.double(1.5)) == hex("00500000 000000000000f83f"))
        #expect(XPCCoding.encode(.date(1_000_000_000)) == hex("00700000 00ca9a3b00000000"))
        #expect(XPCCoding.encode(.fd(7)) == hex("00b00000 07000000"))
        #expect(XPCCoding.encode(.shmem(0x4000)) == hex("00c00000 00400000 00000000"))
    }

    @Test func dataIsPadded() {
        #expect(XPCCoding.encode(.data(Data([1, 2, 3]))) == hex("00800000 03000000 01020300"))
        #expect(XPCCoding.encode(.data(Data([1, 2, 3, 4]))) == hex("00800000 04000000 01020304"))
        #expect(XPCCoding.encode(.data(Data())) == hex("00800000 00000000"))
    }

    @Test func uuid() {
        let u = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
        #expect(XPCCoding.encode(.uuid(u)) == hex("00a00000 00112233445566778899aabbccddeeff"))
    }

    @Test func dictionary() {
        let encoded = XPCCoding.encode(["a": true])
        #expect(encoded == hex("00f00000 10000000 01000000 61000000 00200000 01000000"))
        let keyOfFour = XPCCoding.encode(["abcd": .null])
        #expect(keyOfFour == hex("00f00000 10000000 01000000 61626364 00000000 00100000"))
        #expect(XPCCoding.encode(.dictionary(XPCDict())) == hex("00f00000 04000000 00000000"))
    }

    @Test func array() {
        let encoded = XPCCoding.encode([.uint64(1), "x"])
        #expect(encoded == hex("00e00000 1c000000 02000000 00400000 0100000000000000 00900000 02000000 78000000"))
    }

    @Test func fileTransfer() {
        let encoded = XPCCoding.encode(.fileTransfer(id: 5, ["s": .uint64(9)]))
        #expect(encoded == hex("00a00100 0500000000000000 00f00000 14000000 01000000 73000000 00400000 0900000000000000"))
    }

    @Test func roundTrip() throws {
        let value: XPCObject = [
            "MessageType": "Handshake",
            "MessagingProtocolVersion": .uint64(7),
            "UUID": .uuid(UUID()),
            "Properties": [
                "RemoteXPCVersionFlags": .uint64(0x0100_0000_0000_0006),
                "SensitivePropertiesVisible": true,
                "Nested": [.int64(-5), .double(2.25), .data(Data([9, 8, 7, 6, 5])), .null, .date(123)],
            ],
            "Services": .dictionary(XPCDict()),
            "ünïcode": "✓ text",
        ]
        let decoded = try XPCCoding.decode(XPCCoding.encode(value))
        #expect(decoded == value)
        #expect(decoded.dictionary?.keys == ["MessageType", "MessagingProtocolVersion", "UUID", "Properties", "Services", "ünïcode"])
    }

    @Test func decodeErrors() {
        #expect(throws: XPCCodingError.self) { try XPCCoding.decode(hex("00900000 08000000 6869")) }
        #expect(throws: XPCCodingError.self) { try XPCCoding.decode(hex("00d00000")) }
        #expect(throws: XPCCodingError.self) { try XPCCoding.decode(hex("00f00000 ff000000 01000000")) }
    }

    @Test func accessors() {
        let d: XPCObject = ["Port": "58783", "n": .uint64(3), "b": true]
        #expect(d["Port"]?.int == 58783)
        #expect(d["n"]?.int == 3)
        #expect(d["b"]?.bool == true)
        #expect(d["missing"] == nil)
    }
}

@Suite struct XPCMessageWrapper {
    /// The first message a RemoteXPC client sends: an empty dictionary with message id 0,
    /// as seen in captures of Xcode and other clients.
    static let emptyRequest = hex("920bb029 01000000 1400000000000000 0000000000000000 42371342 05000000 00f00000 04000000 00000000")

    @Test func emptyDictionaryRequest() {
        #expect(XPCMessage.request([:], messageID: 0, wantingReply: false).encoded() == Self.emptyRequest)
    }

    @Test func headerOnlyMessages() {
        let rootOpen = XPCMessage(flags: [.alwaysSet, .rootChannelOpen], messageID: 0).encoded()
        #expect(rootOpen == hex("920bb029 01020000 0000000000000000 0000000000000000"))
        let replyOpen = XPCMessage(flags: [.alwaysSet, .initHandshake], messageID: 0).encoded()
        #expect(replyOpen == hex("920bb029 01004000 0000000000000000 0000000000000000"))
    }

    @Test func requestFlags() {
        let m = XPCMessage.request(["a": true], messageID: 3, wantingReply: true)
        #expect(m.flags.rawValue == 0x10101)
        let bytes = m.encoded()
        #expect(bytes.prefix(24) == hex("920bb029 01010100 2000000000000000 0300000000000000"))
    }

    @Test func parseWholeAndPartial() throws {
        let one = XPCMessage.request(["k": "v"], messageID: 1, wantingReply: true).encoded()
        let two = XPCMessage(flags: .alwaysSet, messageID: 2).encoded()
        var buffer = one + two
        let first = try #require(try XPCMessage.parse(buffer))
        #expect(first.consumed == one.count)
        #expect(first.message.body?["k"]?.string == "v")
        buffer.removeFirst(first.consumed)
        let second = try #require(try XPCMessage.parse(buffer))
        #expect(second.message.body == nil)
        #expect(second.message.messageID == 2)
        #expect(try XPCMessage.parse(one.prefix(30)) == nil)
        #expect(try XPCMessage.parse(one.prefix(10)) == nil)
    }

    @Test func badMagic() {
        #expect(throws: XPCCodingError.self) { try XPCMessage.parse(hex("00000000 01000000 0000000000000000 0000000000000000")) }
    }
}
