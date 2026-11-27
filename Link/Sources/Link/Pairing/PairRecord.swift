import CryptoKit
import Foundation

/// Our pairing with one device: the host identity we registered on it and what it told us about itself.
public struct PairRecord: Equatable {
    public var hostIdentifier: String
    public var hostPrivateKey: Data
    public var hostName: String
    public var deviceIdentifier: String?
    public var devicePublicKey: Data?
    public var deviceInfo: Data?
    public var created: Date

    public init(hostIdentifier: String = UUID().uuidString, hostPrivateKey: Data? = nil, hostName: String,
                deviceIdentifier: String? = nil, devicePublicKey: Data? = nil, deviceInfo: Data? = nil, created: Date = Date())
    {
        self.hostIdentifier = hostIdentifier
        self.hostPrivateKey = hostPrivateKey ?? Curve25519.Signing.PrivateKey().rawRepresentation
        self.hostName = hostName
        self.deviceIdentifier = deviceIdentifier
        self.devicePublicKey = devicePublicKey
        self.deviceInfo = deviceInfo
        self.created = created
    }

    public var signingKey: Curve25519.Signing.PrivateKey {
        get throws { try Curve25519.Signing.PrivateKey(rawRepresentation: hostPrivateKey) }
    }

    public var hostPublicKey: Data {
        (try? signingKey.publicKey.rawRepresentation) ?? Data()
    }

    /// The device's `altIRK` from its pair-setup information, which its Bonjour `authTag` is made from.
    public var deviceAltIRK: Data? {
        guard let deviceInfo, let info = try? OPACK.decode(deviceInfo) else { return nil }
        return info["altIRK"]?.bytes
    }

    public func plist() throws -> Data {
        var entries: [String: Any] = [
            "hostIdentifier": hostIdentifier,
            "hostPrivateKey": hostPrivateKey,
            "hostPublicKey": hostPublicKey,
            "hostName": hostName,
            "created": created,
        ]
        if let deviceIdentifier { entries["deviceIdentifier"] = deviceIdentifier }
        if let devicePublicKey { entries["devicePublicKey"] = devicePublicKey }
        if let deviceInfo { entries["deviceInfo"] = deviceInfo }
        return try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
    }

    public enum LoadError: Error, CustomStringConvertible {
        case notADictionary
        case missing(String)
        case badKey

        public var description: String {
            switch self {
            case .notADictionary: return "the pair record is not a property list dictionary"
            case .missing(let key): return "the pair record has no \(key)"
            case .badKey: return "the pair record's host key is not an Ed25519 private key"
            }
        }
    }

    public init(plist data: Data) throws {
        guard let entries = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw LoadError.notADictionary
        }
        guard let identifier = entries["hostIdentifier"] as? String else { throw LoadError.missing("hostIdentifier") }
        guard let key = entries["hostPrivateKey"] as? Data else { throw LoadError.missing("hostPrivateKey") }
        guard (try? Curve25519.Signing.PrivateKey(rawRepresentation: key)) != nil else { throw LoadError.badKey }
        self.init(
            hostIdentifier: identifier,
            hostPrivateKey: key,
            hostName: entries["hostName"] as? String ?? "",
            deviceIdentifier: entries["deviceIdentifier"] as? String,
            devicePublicKey: entries["devicePublicKey"] as? Data,
            deviceInfo: entries["deviceInfo"] as? Data,
            created: entries["created"] as? Date ?? Date(timeIntervalSince1970: 0))
    }

    public static func load(_ url: URL) throws -> PairRecord {
        try PairRecord(plist: try Data(contentsOf: url))
    }

    public func save(_ url: URL) throws {
        try plist().write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
