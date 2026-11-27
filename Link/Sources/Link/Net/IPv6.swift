import Darwin
import Foundation

public struct IPv6Address: Hashable, CustomStringConvertible {
    public let bytes: Data

    public init?(_ text: String) {
        var raw = in6_addr()
        let address = text.split(separator: "%").first.map(String.init) ?? text
        guard inet_pton(AF_INET6, address, &raw) == 1 else { return nil }
        bytes = withUnsafeBytes(of: &raw) { Data($0) }
    }

    public init?(bytes: Data) {
        guard bytes.count == 16 else { return nil }
        self.bytes = Data(bytes)
    }

    public var description: String {
        var raw = in6_addr()
        withUnsafeMutableBytes(of: &raw) { $0.copyBytes(from: bytes) }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &raw, &buffer, socklen_t(buffer.count)) != nil else { return bytes.hex }
        return String(cString: buffer)
    }
}

/// An IPv6 packet with no extension headers, which is all the tunnel carries for TCP and UDP.
public struct IPv6Packet: Equatable {
    public static let headerLength = 40
    public static let tcp: UInt8 = 6
    public static let udp: UInt8 = 17
    public static let icmpv6: UInt8 = 58

    public var source: IPv6Address
    public var destination: IPv6Address
    public var nextHeader: UInt8
    public var hopLimit: UInt8
    public var trafficClass: UInt8 = 0
    public var flowLabel: UInt32 = 0
    public var payload: Data

    public init(source: IPv6Address, destination: IPv6Address, nextHeader: UInt8, hopLimit: UInt8 = 64, payload: Data) {
        self.source = source
        self.destination = destination
        self.nextHeader = nextHeader
        self.hopLimit = hopLimit
        self.payload = payload
    }

    public static func parse(_ data: Data) -> IPv6Packet? {
        let bytes = [UInt8](data)
        guard bytes.count >= headerLength, bytes[0] >> 4 == 6 else { return nil }
        let length = Int(bytes[4]) << 8 | Int(bytes[5])
        guard bytes.count >= headerLength + length else { return nil }
        var packet = IPv6Packet(
            source: IPv6Address(bytes: Data(bytes[8..<24]))!,
            destination: IPv6Address(bytes: Data(bytes[24..<40]))!,
            nextHeader: bytes[6], hopLimit: bytes[7],
            payload: Data(bytes[headerLength..<(headerLength + length)]))
        packet.trafficClass = (bytes[0] & 0x0F) << 4 | bytes[1] >> 4
        packet.flowLabel = UInt32(bytes[1] & 0x0F) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        return packet
    }

    public func encoded() -> Data {
        var out = Data(capacity: IPv6Packet.headerLength + payload.count)
        out.append(0x60 | trafficClass >> 4)
        out.append((trafficClass & 0x0F) << 4 | UInt8((flowLabel >> 16) & 0x0F))
        out.append(UInt8((flowLabel >> 8) & 0xFF))
        out.append(UInt8(flowLabel & 0xFF))
        out.append(UInt8(payload.count >> 8))
        out.append(UInt8(payload.count & 0xFF))
        out.append(nextHeader)
        out.append(hopLimit)
        out.append(source.bytes)
        out.append(destination.bytes)
        out.append(payload)
        return out
    }

    /// Total length of the packet at the start of `buffer`, once its header has arrived.
    public static func length(ofPacketAt buffer: Data) -> Int? {
        guard buffer.count >= headerLength else { return nil }
        let start = buffer.startIndex
        return headerLength + (Int(buffer[start + 4]) << 8 | Int(buffer[start + 5]))
    }
}

/// The internet checksum (RFC 1071) with the IPv6 pseudo-header (RFC 8200, section 8.1).
public enum Checksum {
    public static func ones(_ data: Data, initial: UInt32 = 0) -> UInt32 {
        var sum = initial
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            while index + 1 < bytes.count {
                sum &+= UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
                index += 2
            }
            if index < bytes.count { sum &+= UInt32(bytes[index]) << 8 }
        }
        return sum
    }

    public static func fold(_ sum: UInt32) -> UInt16 {
        var value = sum
        while value >> 16 != 0 { value = (value & 0xFFFF) + (value >> 16) }
        return ~UInt16(value)
    }

    public static func upperLayer(source: IPv6Address, destination: IPv6Address, nextHeader: UInt8, payload: Data) -> UInt16 {
        var sum = ones(source.bytes)
        sum = ones(destination.bytes, initial: sum)
        let length = UInt32(payload.count)
        sum &+= length >> 16
        sum &+= length & 0xFFFF
        sum &+= UInt32(nextHeader)
        sum = ones(payload, initial: sum)
        return fold(sum)
    }
}
