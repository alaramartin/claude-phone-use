import Foundation

/// An unsigned integer of any size, enough for SRP: bytes in and out, add, subtract, multiply,
/// remainder and modular exponentiation. Limbs are 32-bit, least significant first.
public struct BigUInt: Equatable, Comparable, CustomStringConvertible {
    public private(set) var limbs: [UInt32]

    public init() {
        limbs = []
    }

    public init(_ value: UInt64) {
        limbs = [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)]
        normalize()
    }

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    /// Reads big-endian bytes.
    public init(_ bytes: Data) {
        let raw = [UInt8](bytes)
        var out = [UInt32](repeating: 0, count: (raw.count + 3) / 4)
        for (index, byte) in raw.reversed().enumerated() {
            out[index / 4] |= UInt32(byte) << (8 * UInt32(index % 4))
        }
        self.init(limbs: out)
    }

    public init?(hex: String) {
        guard let data = Data(hex: hex.count % 2 == 0 ? hex : "0" + hex) else { return nil }
        self.init(data)
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    public var isZero: Bool { limbs.isEmpty }

    public var bitWidth: Int {
        guard let last = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    /// Big-endian bytes with no leading zeros (one zero byte for zero).
    public var bytes: Data {
        let count = max(1, (bitWidth + 7) / 8)
        return bytes(padded: count)
    }

    /// Big-endian bytes, left-padded with zeros to `length`.
    public func bytes(padded length: Int) -> Data {
        var out = [UInt8](repeating: 0, count: length)
        for index in 0..<min(length, limbs.count * 4) {
            out[length - 1 - index] = UInt8(truncatingIfNeeded: limbs[index / 4] >> (8 * UInt32(index % 4)))
        }
        return Data(out)
    }

    public var description: String { bytes.hex }

    public static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        compare(lhs.limbs, rhs.limbs) < 0
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        var index = a.count - 1
        while index >= 0 {
            if a[index] != b[index] { return a[index] < b[index] ? -1 : 1 }
            index -= 1
        }
        return 0
    }

    public static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var out = [UInt32](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for index in 0..<count {
            let sum = UInt64(index < lhs.limbs.count ? lhs.limbs[index] : 0)
                + UInt64(index < rhs.limbs.count ? rhs.limbs[index] : 0) + carry
            out[index] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        out[count] = UInt32(carry)
        return BigUInt(limbs: out)
    }

    /// Subtraction; the left side must not be smaller.
    public static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt subtraction would go below zero")
        var out = lhs.limbs
        var borrow: Int64 = 0
        for index in 0..<out.count {
            var difference = Int64(out[index]) - Int64(index < rhs.limbs.count ? rhs.limbs[index] : 0) - borrow
            if difference < 0 {
                difference += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            out[index] = UInt32(difference)
        }
        return BigUInt(limbs: out)
    }

    public static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return BigUInt() }
        let a = lhs.limbs
        let b = rhs.limbs
        var out = [UInt32](repeating: 0, count: a.count + b.count)
        out.withUnsafeMutableBufferPointer { result in
            for i in 0..<a.count {
                var carry: UInt64 = 0
                let ai = UInt64(a[i])
                if ai == 0 { continue }
                for j in 0..<b.count {
                    let product = ai * UInt64(b[j]) + UInt64(result[i + j]) + carry
                    result[i + j] = UInt32(truncatingIfNeeded: product)
                    carry = product >> 32
                }
                result[i + b.count] = UInt32(carry)
            }
        }
        return BigUInt(limbs: out)
    }

    /// Quotient and remainder (Knuth, algorithm D).
    public static func divide(_ lhs: BigUInt, _ rhs: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) {
        precondition(!rhs.isZero, "BigUInt division by zero")
        if lhs < rhs { return (BigUInt(), lhs) }
        if rhs.limbs.count == 1 {
            let divisor = UInt64(rhs.limbs[0])
            var quotient = [UInt32](repeating: 0, count: lhs.limbs.count)
            var remainder: UInt64 = 0
            for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
                let current = (remainder << 32) | UInt64(lhs.limbs[index])
                quotient[index] = UInt32(current / divisor)
                remainder = current % divisor
            }
            return (BigUInt(limbs: quotient), BigUInt(remainder))
        }

        let shift = rhs.limbs.last!.leadingZeroBitCount
        let v = shiftedLeft(rhs.limbs, by: shift)
        var u = shiftedLeft(lhs.limbs, by: shift)
        if u.count == lhs.limbs.count { u.append(0) }
        let n = v.count
        let m = u.count - n
        var quotient = [UInt32](repeating: 0, count: m)
        let top = UInt64(v[n - 1])
        let second = UInt64(v[n - 2])
        let base: UInt64 = 1 << 32

        for j in stride(from: m - 1, through: 0, by: -1) {
            let numerator = (UInt64(u[j + n]) << 32) | UInt64(u[j + n - 1])
            var qhat = numerator / top
            var rhat = numerator % top
            while qhat >= base || qhat * second > ((rhat << 32) | UInt64(u[j + n - 2])) {
                qhat -= 1
                rhat += top
                if rhat >= base { break }
            }
            var borrow: Int64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let product = qhat * UInt64(v[i]) + carry
                carry = product >> 32
                let difference = Int64(u[i + j]) - Int64(product & 0xFFFF_FFFF) - borrow
                u[i + j] = UInt32(truncatingIfNeeded: difference)
                borrow = difference < 0 ? 1 : 0
            }
            let difference = Int64(u[j + n]) - Int64(carry) - borrow
            u[j + n] = UInt32(truncatingIfNeeded: difference)
            if difference < 0 {
                qhat -= 1
                var addCarry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(u[i + j]) + UInt64(v[i]) + addCarry
                    u[i + j] = UInt32(truncatingIfNeeded: sum)
                    addCarry = sum >> 32
                }
                u[j + n] = UInt32(truncatingIfNeeded: UInt64(u[j + n]) + addCarry)
            }
            quotient[j] = UInt32(qhat)
        }
        let remainder = shiftedRight(Array(u[0..<n]), by: shift)
        return (BigUInt(limbs: quotient), BigUInt(limbs: remainder))
    }

    private static func shiftedLeft(_ limbs: [UInt32], by shift: Int) -> [UInt32] {
        if shift == 0 { return limbs }
        var out = [UInt32](repeating: 0, count: limbs.count + 1)
        for index in 0..<limbs.count {
            out[index] |= limbs[index] << UInt32(shift)
            out[index + 1] = limbs[index] >> UInt32(32 - shift)
        }
        if out.last == 0 { out.removeLast() }
        return out
    }

    private static func shiftedRight(_ limbs: [UInt32], by shift: Int) -> [UInt32] {
        if shift == 0 { return limbs }
        var out = [UInt32](repeating: 0, count: limbs.count)
        for index in 0..<limbs.count {
            out[index] = limbs[index] >> UInt32(shift)
            if index + 1 < limbs.count { out[index] |= limbs[index + 1] << UInt32(32 - shift) }
        }
        return out
    }

    public static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        divide(lhs, rhs).remainder
    }

    public static func / (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        divide(lhs, rhs).quotient
    }

    func bit(_ index: Int) -> Bool {
        let limb = index / 32
        guard limb < limbs.count else { return false }
        return (limbs[limb] >> UInt32(index % 32)) & 1 == 1
    }

    /// `self ^ exponent mod modulus`, left to right square and multiply.
    public func power(_ exponent: BigUInt, modulus: BigUInt) -> BigUInt {
        if modulus == BigUInt(1) { return BigUInt() }
        var result = BigUInt(1)
        let base = self % modulus
        var index = exponent.bitWidth - 1
        while index >= 0 {
            result = (result * result) % modulus
            if exponent.bit(index) { result = (result * base) % modulus }
            index -= 1
        }
        return result
    }
}
