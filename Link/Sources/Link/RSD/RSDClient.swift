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

    /// Connects RemoteXPC on `stream` and reads the device's peer info, which it sends unprompted.
    /// The ports the device lists accept connections only while this connection stays open.
    /// With `sendHandshake`, the host announces itself first; an iPhone on iOS 27 answers that
    /// with its peer info and then resets the whole connection, closing the listed ports.
    public static func connect(on stream: ByteStream, hostUUID: UUID = UUID(), sendHandshake: Bool = false, timeout: Double = 10,
                               log: ((String) -> Void)? = nil) async throws -> RSDSession {
        let connection = RemoteXPCConnection(stream: stream)
        if let log { await connection.setLog(log) }
        do {
            try await connection.connect()
            if sendHandshake {
                try await connection.send(handshake(hostUUID: hostUUID), wantingReply: false)
            }
            var reply = try await connection.receiveDictionary(timeout: timeout)
            while reply["Services"] == nil {
                log?("skipping a message without Services: \(reply.keys)")
                reply = try await connection.receiveDictionary(timeout: timeout)
            }
            return RSDSession(info: RSDPeerInfo(reply), connection: connection)
        } catch {
            await connection.close()
            throw error
        }
    }

    /// Reads the peer info and closes the connection.
    public static func discover(on stream: ByteStream, hostUUID: UUID = UUID(), sendHandshake: Bool = false, timeout: Double = 10,
                                log: ((String) -> Void)? = nil) async throws -> RSDPeerInfo {
        let session = try await connect(on: stream, hostUUID: hostUUID, sendHandshake: sendHandshake, timeout: timeout, log: log)
        await session.close()
        return session.info
    }
}

/// An open RSD connection and what the device listed on it.
public final class RSDSession {
    public let info: RSDPeerInfo
    public let connection: RemoteXPCConnection

    init(info: RSDPeerInfo, connection: RemoteXPCConnection) {
        self.info = info
        self.connection = connection
    }

    public func close() async {
        await connection.close()
    }
}
