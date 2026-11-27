import Foundation

public struct TCPFlags: OptionSet, Hashable, CustomStringConvertible {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let fin = TCPFlags(rawValue: 0x01)
    public static let syn = TCPFlags(rawValue: 0x02)
    public static let rst = TCPFlags(rawValue: 0x04)
    public static let psh = TCPFlags(rawValue: 0x08)
    public static let ack = TCPFlags(rawValue: 0x10)
    public static let urg = TCPFlags(rawValue: 0x20)

    public var description: String {
        var out = ""
        if contains(.syn) { out += "S" }
        if contains(.fin) { out += "F" }
        if contains(.rst) { out += "R" }
        if contains(.psh) { out += "P" }
        if contains(.ack) { out += "." }
        return out.isEmpty ? "none" : out
    }
}

public struct TCPSegment: Equatable, CustomStringConvertible {
    public var sourcePort: UInt16
    public var destinationPort: UInt16
    public var sequence: UInt32
    public var acknowledgment: UInt32
    public var flags: TCPFlags
    public var window: UInt16
    public var urgentPointer: UInt16 = 0
    public var mss: UInt16?
    public var options = Data()
    public var payload: Data

    public init(sourcePort: UInt16, destinationPort: UInt16, sequence: UInt32, acknowledgment: UInt32,
                flags: TCPFlags, window: UInt16, mss: UInt16? = nil, payload: Data = Data())
    {
        self.sourcePort = sourcePort
        self.destinationPort = destinationPort
        self.sequence = sequence
        self.acknowledgment = acknowledgment
        self.flags = flags
        self.window = window
        self.mss = mss
        self.payload = payload
    }

    /// Sequence space the segment takes up: its data, plus one each for SYN and FIN.
    public var length: UInt32 {
        UInt32(payload.count) + (flags.contains(.syn) ? 1 : 0) + (flags.contains(.fin) ? 1 : 0)
    }

    public var description: String {
        "\(sourcePort)>\(destinationPort) [\(flags)] seq \(sequence) ack \(acknowledgment) win \(window) len \(payload.count)"
    }

    public enum ParseError: Error, Equatable {
        case tooShort
        case badOffset
        case badChecksum(found: UInt16, expected: UInt16)
    }

    /// Parses a TCP segment carried by `packet`, checking its checksum.
    public static func parse(_ packet: IPv6Packet) throws -> TCPSegment {
        let raw = packet.payload
        let bytes = [UInt8](raw)
        guard bytes.count >= 20 else { throw ParseError.tooShort }
        let offset = Int(bytes[12] >> 4) * 4
        guard offset >= 20, offset <= bytes.count else { throw ParseError.badOffset }
        let found = UInt16(bytes[16]) << 8 | UInt16(bytes[17])
        var zeroed = raw
        zeroed[zeroed.startIndex + 16] = 0
        zeroed[zeroed.startIndex + 17] = 0
        let expected = Checksum.upperLayer(source: packet.source, destination: packet.destination, nextHeader: IPv6Packet.tcp, payload: zeroed)
        guard found == expected || (found == 0xFFFF && expected == 0) else {
            throw ParseError.badChecksum(found: found, expected: expected)
        }
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1]) }
        func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) << 16 | UInt32(u16(at + 2)) }
        var segment = TCPSegment(
            sourcePort: u16(0), destinationPort: u16(2), sequence: u32(4), acknowledgment: u32(8),
            flags: TCPFlags(rawValue: bytes[13] & 0x3F), window: u16(14), payload: Data(bytes[offset...]))
        segment.urgentPointer = u16(18)
        segment.options = Data(bytes[20..<offset])
        var index = 20
        while index < offset {
            let kind = bytes[index]
            if kind == 0 { break }
            if kind == 1 {
                index += 1
                continue
            }
            guard index + 1 < offset else { break }
            let length = Int(bytes[index + 1])
            guard length >= 2, index + length <= offset else { break }
            if kind == 2, length == 4 { segment.mss = u16(index + 2) }
            index += length
        }
        return segment
    }

    /// The segment's bytes with its checksum filled in for the given addresses.
    public func encoded(source: IPv6Address, destination: IPv6Address) -> Data {
        var optionBytes = options
        if let mss, options.isEmpty {
            optionBytes = Data([2, 4, UInt8(mss >> 8), UInt8(mss & 0xFF)])
        }
        while optionBytes.count % 4 != 0 { optionBytes.append(0) }
        let headerLength = 20 + optionBytes.count
        var out = Data(capacity: headerLength + payload.count)
        func put16(_ value: UInt16) {
            out.append(UInt8(value >> 8))
            out.append(UInt8(value & 0xFF))
        }
        put16(sourcePort)
        put16(destinationPort)
        put16(UInt16(sequence >> 16))
        put16(UInt16(sequence & 0xFFFF))
        put16(UInt16(acknowledgment >> 16))
        put16(UInt16(acknowledgment & 0xFFFF))
        out.append(UInt8(headerLength / 4) << 4)
        out.append(flags.rawValue)
        put16(window)
        put16(0)
        put16(urgentPointer)
        out.append(optionBytes)
        out.append(payload)
        let checksum = Checksum.upperLayer(source: source, destination: destination, nextHeader: IPv6Packet.tcp, payload: out)
        out[16] = UInt8(checksum >> 8)
        out[17] = UInt8(checksum & 0xFF)
        return out
    }

    public func packet(source: IPv6Address, destination: IPv6Address) -> Data {
        IPv6Packet(source: source, destination: destination, nextHeader: IPv6Packet.tcp,
                   payload: encoded(source: source, destination: destination)).encoded()
    }
}

/// Sequence number arithmetic modulo 2^32 (RFC 1982 style).
@inline(__always) func seqLT(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) < 0 }
@inline(__always) func seqLE(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) <= 0 }
@inline(__always) func seqGT(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) > 0 }
@inline(__always) func seqGE(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) >= 0 }
