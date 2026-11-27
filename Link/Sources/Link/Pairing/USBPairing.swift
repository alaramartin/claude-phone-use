import Foundation
import Network

/// Pairing over the USB link, where the device lets a new host ask for trust: RSD on the device's
/// USB network interface lists the untrusted tunnel service, which speaks remote pairing over RemoteXPC.
public enum USBPairing {
    public static let untrustedTunnelService = "com.apple.internal.dt.coredevice.untrusted.tunnelservice"

    /// RSD services the device advertises, leaving out loopback.
    public static func findRSD(seconds: Double = 4) async -> [Bonjour.Found] {
        await Bonjour.browse(Bonjour.remoteServiceDiscovery, seconds: seconds).filter { !$0.interfaces.contains("lo0") }
    }

    /// An open control channel to the untrusted tunnel service. The RSD session has to stay open
    /// while the service is in use.
    public struct ServiceLink {
        public let rsd: RSDSession
        public let host: String
        public let port: UInt16
        public let channel: ControlChannel
        public let handshake: HandshakeReply

        public func close() async {
            channel.close()
            await rsd.close()
        }
    }

    public static func openRSD(_ found: Bonjour.Found, log: @escaping (String) -> Void) async throws -> (RSDSession, String) {
        let stream = try await SocketStream.connect(endpoint: found.endpoint)
        guard let remote = stream.remoteHostAndPort else {
            stream.close()
            throw PairingError.unexpected("no remote address for \(found)", nil)
        }
        log("RSD at [\(remote.host)]:\(remote.port)")
        let session = try await RSDClient.connect(on: stream)
        return (session, remote.host)
    }

    public static func openService(rsd: RSDSession, host: String, log: @escaping (String) -> Void) async throws -> ServiceLink {
        guard let service = rsd.info.service(untrustedTunnelService) else {
            throw PairingError.unexpected("RSD does not list \(untrustedTunnelService); services: \(rsd.info.services.map(\.name))", nil)
        }
        log("\(untrustedTunnelService) on port \(service.port)")
        let stream = try await SocketStream.connect(host: host, port: service.port)
        let xpc = RemoteXPCConnection(stream: stream)
        try await xpc.connect()
        let transport = XPCControlTransport(connection: xpc)
        transport.log = { log("xpc \($0)") }
        let channel = ControlChannel(transport: transport)
        channel.unsignedSequenceNumbers = true
        let handshake = try await withTimeout(15, "handshake") { try await channel.handshake() }
        log("handshake: \(handshake.raw)")
        return ServiceLink(rsd: rsd, host: host, port: service.port, channel: channel, handshake: handshake)
    }

    /// Asks the device for trust and makes a pair record. The device shows Trust This Computer and
    /// waits for the tap and the passcode.
    public static func pair(_ link: ServiceLink, hostName: String, log: @escaping (String) -> Void) async throws -> PairSetup.Result {
        do {
            _ = try await withTimeout(15, "pair-verify attempt") {
                try await PairVerify.run(link.channel, record: PairRecord(hostName: hostName), log: log)
            }
            log("pair-verify with a fresh identity succeeded, which it should not")
        } catch let error as PairingError {
            log("pair-verify with no pairing failed as expected: \(error)")
        }
        return try await PairSetup.run(link.channel, hostName: hostName, log: log)
    }
}
