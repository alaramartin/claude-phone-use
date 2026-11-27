import Foundation

/// A service the device's RemoteServiceDiscovery lists.
public struct RSDService: Equatable {
    public var name: String
    public var port: UInt16
    public var entitlement: String?
    public var properties: XPCDict

    /// Whether the service speaks RemoteXPC; the others take a lockdown-style plist checkin.
    public var usesRemoteXPC: Bool { properties["UsesRemoteXPC"]?.bool ?? false }

    /// The CoreDevice feature identifiers the service handles, if it lists any.
    public var features: [String] { properties["Features"]?.array?.compactMap(\.string) ?? [] }

    public var serviceVersion: Int? { properties["ServiceVersion"]?.int }
}

/// What the device's RemoteServiceDiscovery sends after the handshake.
public struct RSDPeerInfo {
    public var raw: XPCDict
    public var uuid: UUID?
    public var messagingProtocolVersion: Int?
    public var properties: XPCDict
    public var services: [RSDService]

    public init(_ raw: XPCDict) {
        self.raw = raw
        uuid = raw["UUID"]?.uuid
        messagingProtocolVersion = raw["MessagingProtocolVersion"]?.int
        properties = raw["Properties"]?.dictionary ?? XPCDict()
        services = (raw["Services"]?.dictionary ?? XPCDict()).compactMap { name, value in
            guard let info = value.dictionary, let port = info["Port"]?.int, let port16 = UInt16(exactly: port) else { return nil }
            return RSDService(
                name: name,
                port: port16,
                entitlement: info["Entitlement"]?.string,
                properties: info["Properties"]?.dictionary ?? XPCDict()
            )
        }
        .sorted { $0.name < $1.name }
    }

    public func service(_ name: String) -> RSDService? { services.first { $0.name == name } }

    /// The services that handle a CoreDevice feature.
    public func services(withFeature feature: String) -> [RSDService] {
        services.filter { $0.features.contains(feature) }
    }
}

/// The RemoteServiceDiscovery client: the first thing to talk to on a device's tunnel address.
public enum RSDClient {
    public static let port: UInt16 = 58783
    public static let messagingProtocolVersion: UInt64 = 7
    public static let remoteXPCVersionFlags: UInt64 = 0x0100_0000_0000_0006

    /// The handshake a host sends to announce itself.
    public static func handshake(hostUUID: UUID) -> XPCDict {
        [
            "MessageType": "Handshake",
            "MessagingProtocolVersion": .uint64(messagingProtocolVersion),
            "UUID": .uuid(hostUUID),
            "Properties": [
                "RemoteXPCVersionFlags": .uint64(remoteXPCVersionFlags),
                "SensitivePropertiesVisible": true,
            ],
            "Services": .dictionary(XPCDict()),
        ]
    }

    /// Connects RemoteXPC on `stream`, sends the handshake and returns the device's peer info.
    /// The connection is closed afterwards.
    public static func discover(on stream: ByteStream, hostUUID: UUID = UUID(), timeout: Double = 10,
                                log: ((String) -> Void)? = nil) async throws -> RSDPeerInfo {
        let connection = RemoteXPCConnection(stream: stream)
        if let log { await connection.setLog(log) }
        do {
            try await connection.connect()
            try await connection.send(handshake(hostUUID: hostUUID), wantingReply: false)
            var reply = try await connection.receiveDictionary(timeout: timeout)
            while reply["Services"] == nil {
                log?("skipping a message without Services: \(reply.keys)")
                reply = try await connection.receiveDictionary(timeout: timeout)
            }
            await connection.close()
            return RSDPeerInfo(reply)
        } catch {
            await connection.close()
            throw error
        }
    }
}
