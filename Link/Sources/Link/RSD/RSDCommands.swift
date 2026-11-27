import Foundation

/// linktool commands for RemoteServiceDiscovery, and through `ServiceCommands` the services it lists.
public enum RSDCommands {
    public static func register() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Tool.commands["rsd"] = rsd
        Tool.commands["rsd-trace"] = { await rsd($0, trace: true) }
        ServiceCommands.register()
    }

    static func usage(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func parseHostPort(_ arguments: [String]) -> (String, UInt16)? {
        guard let host = arguments.first else { return nil }
        let port = arguments.count > 1 ? UInt16(arguments[1]) : RSDClient.port
        guard let port else { return nil }
        return (host, port)
    }

    /// `rsd <host> [port]`: the device's properties and every service it lists.
    static func rsd(_ arguments: [String]) async { await rsd(arguments, trace: false) }

    static func rsd(_ arguments: [String], trace: Bool) async {
        guard let (host, port) = parseHostPort(arguments) else {
            usage("linktool rsd <host> [port]")
            return
        }
        do {
            let stream = try await SocketStream.connect(host: host, port: port)
            let info = try await RSDClient.discover(on: stream, log: trace ? { print("· " + $0) } : nil)
            print(render(info))
        } catch {
            print("rsd failed: \(error)")
        }
    }

    public static func render(_ info: RSDPeerInfo) -> String {
        var lines: [String] = []
        lines.append("UUID: \(info.uuid?.uuidString ?? "-")")
        lines.append("MessagingProtocolVersion: \(info.messagingProtocolVersion.map(String.init) ?? "-")")
        lines.append("Properties:")
        for (key, value) in info.properties {
            lines.append("  \(key): \(XPCDescribe.render(value, indent: 1))")
        }
        lines.append("Services (\(info.services.count)):")
        for service in info.services {
            var line = "  \(service.name)  port \(service.port)"
            line += service.usesRemoteXPC ? "  remotexpc" : "  checkin"
            if let version = service.serviceVersion { line += "  v\(version)" }
            if let entitlement = service.entitlement { line += "  entitlement \(entitlement)" }
            lines.append(line)
            for (key, value) in service.properties where !["UsesRemoteXPC", "ServiceVersion", "Features"].contains(key) {
                lines.append("      \(key): \(XPCDescribe.render(value, indent: 3))")
            }
            for feature in service.features {
                lines.append("      feature \(feature)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
