import Foundation
import Network

/// Finds the device's services on the local links.
public enum Bonjour {
    public struct Found: CustomStringConvertible {
        public let endpoint: NWEndpoint
        public let name: String
        public let type: String
        public let interfaces: [String]
        public let txt: [String: String]

        public var description: String {
            "\(name) \(type) on \(interfaces.isEmpty ? "?" : interfaces.joined(separator: ","))"
                + (txt.isEmpty ? "" : " " + txt.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        }
    }

    public static let remotePairing = "_remotepairing._tcp"
    public static let remoteServiceDiscovery = "_remoted._tcp"

    /// Browses for `type` for `seconds` and returns what was seen.
    public static func browse(_ type: String, seconds: Double = 3) async -> [Found] {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
        let latest = ResultBox()
        browser.browseResultsChangedHandler = { results, _ in latest.set(results) }
        browser.start(queue: DispatchQueue(label: "link.bonjour"))
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        browser.cancel()
        let seen = latest.get()
        return seen.map { result in
            var name = "\(result.endpoint)"
            if case .service(let serviceName, _, _, _) = result.endpoint { name = serviceName }
            var txt: [String: String] = [:]
            if case .bonjour(let record) = result.metadata {
                for (key, entry) in record {
                    switch entry {
                    case .string(let value): txt[key] = value
                    case .data(let value): txt[key] = value.hex
                    case .empty, .none: txt[key] = ""
                    @unknown default: txt[key] = "?"
                    }
                }
            }
            return Found(endpoint: result.endpoint, name: name, type: type, interfaces: result.interfaces.map(\.name), txt: txt)
        }.sorted { $0.description < $1.description }
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var results: Set<NWBrowser.Result> = []

    func set(_ value: Set<NWBrowser.Result>) {
        lock.lock()
        results = value
        lock.unlock()
    }

    func get() -> Set<NWBrowser.Result> {
        lock.lock()
        defer { lock.unlock() }
        return results
    }
}

extension SocketStream {
    /// Connects to any Network.framework endpoint, such as a Bonjour service.
    public static func connect(endpoint: NWEndpoint, interface: NWInterface? = nil, timeout: Double = 10) async throws -> SocketStream {
        let parameters = NWParameters.tcp
        if let interface { parameters.requiredInterface = interface }
        let stream = SocketStream(connection: NWConnection(to: endpoint, using: parameters))
        try await withTimeout(timeout, "connecting to \(endpoint)") {
            try await stream.startConnection()
        }
        return stream
    }

    /// The address and port at the other end, once connected.
    public var remoteHostAndPort: (host: String, port: UInt16)? {
        guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv6(let address):
            var text = "\(address)"
            if !text.contains("%"), let interface = address.interface { text += "%\(interface.name)" }
            return (text, port.rawValue)
        default:
            return ("\(host)", port.rawValue)
        }
    }
}
