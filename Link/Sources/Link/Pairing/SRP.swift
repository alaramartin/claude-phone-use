import CryptoKit
import Foundation

/// SRP-6a as Apple's pair-setup uses it (the HomeKit variant): the RFC 5054 3072-bit group, SHA-512,
/// username "Pair-Setup", k = H(N | PAD(g)), u = H(PAD(A) | PAD(B)), K = H(S),
/// M1 = H(H(N) xor H(g) | H(I) | s | A | B | K), M2 = H(A | M1 | K).
public struct SRPGroup {
    public let prime: BigUInt
    public let generator: BigUInt
    public let hash: (Data) -> Data

    public var length: Int { (prime.bitWidth + 7) / 8 }

    public func pad(_ value: BigUInt) -> Data { value.bytes(padded: length) }

    public static let rfc5054Prime3072 = BigUInt(hex: """
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD\
        EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F\
        83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B\
        E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510\
        15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7\
        ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C\
        BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
        """)!

    public static let pairSetup = SRPGroup(
        prime: rfc5054Prime3072,
        generator: BigUInt(5),
        hash: { Data(SHA512.hash(data: $0)) }
    )

    public static let rfc5054Prime1024 = BigUInt(hex: """
        EEAF0AB9ADB38DD69C33F80AFA8FC5E86072618775FF3C0B9EA2314C9C256576D674DF7496EA81D3383B4813D692C6E0\
        E0D5D8E250B98BE48E495C1D6089DAD15DC7D7B46154D6B6CE8EF4AD69B15D4982559B297BCF1885C529F566660E57EC\
        68EDBC3C05726CC02FD4CBF4976EAA9AFD5138FE8376435B9FC61D2FC0EB06E3
        """)!

    /// The RFC 5054 appendix B test group (1024-bit, SHA-1).
    public static let rfc5054TestGroup = SRPGroup(
        prime: rfc5054Prime1024,
        generator: BigUInt(2),
        hash: { Data(Insecure.SHA1.hash(data: $0)) }
    )

    public var multiplier: BigUInt {
        BigUInt(hash(prime.bytes + pad(generator)))
    }

    public func scrambler(_ clientPublic: BigUInt, _ serverPublic: BigUInt) -> BigUInt {
        BigUInt(hash(pad(clientPublic) + pad(serverPublic)))
    }

    public func passwordHash(username: String, password: String, salt: Data) -> BigUInt {
        BigUInt(hash(salt + hash(Data("\(username):\(password)".utf8))))
    }

    public func verifier(username: String, password: String, salt: Data) -> BigUInt {
        generator.power(passwordHash(username: username, password: password, salt: salt), modulus: prime)
    }

    public func clientProof(username: String, salt: Data, clientPublic: BigUInt, serverPublic: BigUInt, key: Data) -> Data {
        let hashN = hash(prime.bytes)
        let hashG = hash(generator.bytes)
        let mixed = Data(zip(hashN, hashG).map { $0 ^ $1 })
        return hash(BigUInt(mixed).bytes + hash(Data(username.utf8)) + salt + clientPublic.bytes + serverPublic.bytes + key)
    }

    public func serverProof(clientPublic: BigUInt, clientProof: Data, key: Data) -> Data {
        hash(clientPublic.bytes + clientProof + key)
    }
}

public enum SRPError: Error, Equatable {
    case badServerPublic
    case badClientPublic
    case serverProofMismatch
    case clientProofMismatch
}

public struct SRPClient {
    public let group: SRPGroup
    public let username: String
    public let password: String
    public let privateValue: BigUInt
    public let publicValue: BigUInt

    public private(set) var premaster = BigUInt()
    public private(set) var key = Data()
    public private(set) var proof = Data()
    private var expectedServerProof = Data()

    public init(group: SRPGroup = .pairSetup, username: String = "Pair-Setup", password: String, privateValue: BigUInt? = nil) {
        self.group = group
        self.username = username
        self.password = password
        let secret = privateValue ?? BigUInt(randomBytes(32))
        self.privateValue = secret
        self.publicValue = group.generator.power(secret, modulus: group.prime)
    }

    /// Takes the server's salt and public value B, and computes the session key and the proof M1.
    public mutating func process(salt: Data, serverPublic: Data) throws {
        let b = BigUInt(serverPublic)
        if (b % group.prime).isZero { throw SRPError.badServerPublic }
        let u = group.scrambler(publicValue, b)
        if u.isZero { throw SRPError.badServerPublic }
        let x = group.passwordHash(username: username, password: password, salt: salt)
        let gx = group.generator.power(x, modulus: group.prime)
        let kgx = (group.multiplier * gx) % group.prime
        let base = ((b % group.prime) + group.prime - kgx) % group.prime
        let exponent = privateValue + u * x
        premaster = base.power(exponent, modulus: group.prime)
        key = group.hash(premaster.bytes)
        proof = group.clientProof(username: username, salt: salt, clientPublic: publicValue, serverPublic: b, key: key)
        expectedServerProof = group.serverProof(clientPublic: publicValue, clientProof: proof, key: key)
    }

    public func verifyServer(proof serverProof: Data) throws {
        guard !expectedServerProof.isEmpty, serverProof == expectedServerProof else { throw SRPError.serverProofMismatch }
    }
}

/// The device's half of pair-setup, used by the tests and the fake device.
public struct SRPServer {
    public let group: SRPGroup
    public let username: String
    public let salt: Data
    public let verifier: BigUInt
    public let privateValue: BigUInt
    public let publicValue: BigUInt

    public private(set) var premaster = BigUInt()
    public private(set) var key = Data()
    public private(set) var proof = Data()
    private var expectedClientProof = Data()

    public init(group: SRPGroup = .pairSetup, username: String = "Pair-Setup", password: String, salt: Data, privateValue: BigUInt? = nil) {
        self.group = group
        self.username = username
        self.salt = salt
        let v = group.verifier(username: username, password: password, salt: salt)
        self.verifier = v
        let secret = privateValue ?? BigUInt(randomBytes(32))
        self.privateValue = secret
        self.publicValue = (group.multiplier * v + group.generator.power(secret, modulus: group.prime)) % group.prime
    }

    public mutating func process(clientPublic: Data) throws {
        let a = BigUInt(clientPublic)
        if (a % group.prime).isZero { throw SRPError.badClientPublic }
        let u = group.scrambler(a, publicValue)
        premaster = (a * verifier.power(u, modulus: group.prime)).power(privateValue, modulus: group.prime)
        key = group.hash(premaster.bytes)
        expectedClientProof = group.clientProof(username: username, salt: salt, clientPublic: a, serverPublic: publicValue, key: key)
        proof = group.serverProof(clientPublic: a, clientProof: expectedClientProof, key: key)
    }

    public func verifyClient(proof clientProof: Data) throws {
        guard !expectedClientProof.isEmpty, clientProof == expectedClientProof else { throw SRPError.clientProofMismatch }
    }
}

public func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
    return Data(bytes)
}
