import Foundation

/// The device's accessibility audit daemon over DTX: the service Accessibility Inspector uses.
/// Its inspector cursor walks the elements on screen one by one, like VoiceOver, and reports each.
public struct AXAuditService {
    public static let rsdServiceName = "com.apple.accessibility.axAuditDaemon.remoteserver.shim.remote"

    public enum Direction: Int {
        case previous = 3, next = 4, first = 5, last = 6
    }

    /// One element the inspector cursor landed on.
    public struct Element {
        public var caption: String?
        /// The opaque element reference, which identifies the element across events.
        public var platformElement: Data?
        /// Every string in the event, keyed by its path, for fields this type doesn't name.
        public var strings: [(path: String, value: String)]
        public var raw: Any
    }

    public let connection: DTXConnection

    public init(connection: DTXConnection) {
        self.connection = connection
    }

    /// Checks in to the RSD shim, starts DTX and waits for the device's capabilities.
    public static func open(_ service: RSDService, dial: DeviceDialer, log: ((String) -> Void)? = nil) async throws -> (AXAuditService, [String: Any]) {
        let raw = try await dial(service.port)
        let (stream, _) = try await ServiceCheckin.run(on: raw)
        let connection = DTXConnection(stream: stream)
        if let log { await connection.setLog(log) }
        try await connection.start()
        let capabilities = try await connection.waitForCapabilities()
        return (AXAuditService(connection: connection), capabilities)
    }

    /// Wraps a value the way the daemon's serializer expects: `{ObjectType, Value}`.
    public static func wrap(_ type: String, _ value: Any) -> NSDictionary {
        ["ObjectType": type, "Value": value]
    }

    public static func moveOptions(_ direction: Direction, includeContainers: Bool = true, allowNonAX: Bool = false) -> NSDictionary {
        wrap("passthrough", [
            "allowNonAX": NSNumber(value: allowNonAX ? 1 : 0),
            "direction": NSNumber(value: direction.rawValue),
            "includeContainers": NSNumber(value: includeContainers ? 1 : 0),
        ] as NSDictionary)
    }

    /// Removes `{ObjectType, Value}` wrappers, keeping the type name under "ObjectType" for typed objects.
    public static func unwrap(_ value: Any) -> Any {
        if let d = value as? [String: Any] {
            if let type = d["ObjectType"] as? String, let inner = d["Value"] {
                let unwrapped = unwrap(inner)
                if type == "passthrough" { return unwrapped }
                if var dict = unwrapped as? [String: Any] {
                    dict["ObjectType"] = type
                    return dict
                }
                return ["ObjectType": type, "Value": unwrapped]
            }
            return d.mapValues(unwrap)
        }
        if let a = value as? [Any] { return a.map(unwrap) }
        return value
    }

    static func collectStrings(_ value: Any, path: String, into out: inout [(String, String)]) {
        if let s = value as? String {
            out.append((path, s))
        } else if let d = value as? [String: Any] {
            for key in d.keys.sorted() { collectStrings(d[key]!, path: path.isEmpty ? key : path + "." + key, into: &out) }
        } else if let a = value as? [Any] {
            for (i, item) in a.enumerated() { collectStrings(item, path: path + "[\(i)]", into: &out) }
        }
    }

    static func findData(_ value: Any, key: String) -> Data? {
        if let d = value as? [String: Any] {
            if let data = d[key] as? Data { return data }
            for v in d.values { if let found = findData(v, key: key) { return found } }
        } else if let a = value as? [Any] {
            for v in a { if let found = findData(v, key: key) { return found } }
        }
        return nil
    }

    static func findString(_ value: Any, key: String) -> String? {
        if let d = value as? [String: Any] {
            if let s = d[key] as? String { return s }
            for v in d.values { if let found = findString(v, key: key) { return found } }
        } else if let a = value as? [Any] {
            for v in a { if let found = findString(v, key: key) { return found } }
        }
        return nil
    }

    /// Reads an element out of a `hostInspectorCurrentElementChanged:` event.
    public static func element(from message: DTXMessage) -> Element? {
        guard let first = message.arguments.first?.object else { return nil }
        var value = unwrap(first)
        if let list = value as? [Any], let head = list.first { value = head }
        var strings: [(String, String)] = []
        collectStrings(value, path: "", into: &strings)
        return Element(caption: findString(value, key: "CaptionTextValue_v1"),
                       platformElement: findData(value, key: "PlatformElementValue_v1"),
                       strings: strings.map { (path: $0.0, value: $0.1) }, raw: value)
    }

    public func capabilities() async throws -> Any? {
        try await connection.call("deviceCapabilities")?.object
    }

    /// Walks the inspector cursor from the first element to the last and returns each element once.
    public func elements(limit: Int = 300, eventTimeout: Double = 1.5) async throws -> [Element] {
        try await connection.call("deviceInspectorShowVisuals:", [.object(NSNumber(value: false))], expectsReply: false)
        try await connection.call("deviceSetAppMonitoringEnabled:", [.object(NSNumber(value: true))], expectsReply: false)
        try await connection.call("deviceInspectorSetMonitoredEventType:", [.object(NSNumber(value: 0))], expectsReply: false)
        try await connection.call("deviceInspectorMoveWithOptions:", [.object(Self.moveOptions(.first))], expectsReply: false)

        var seen = Set<Data>()
        var result: [Element] = []
        var misses = 0
        while result.count < limit {
            let message: DTXMessage
            do {
                message = try await withTimeout(eventTimeout, "an inspector event") { try await self.connection.incoming.next() }
            } catch is StreamError {
                misses += 1
                if misses >= 4 { break }
                try await connection.call("deviceInspectorMoveWithOptions:", [.object(Self.moveOptions(.next))], expectsReply: false)
                continue
            }
            guard message.selector == "hostInspectorCurrentElementChanged:", let element = Self.element(from: message) else { continue }
            misses = 0
            let key = element.platformElement ?? Data((element.caption ?? "").utf8)
            if seen.contains(key) { break }
            seen.insert(key)
            result.append(element)
            try await connection.call("deviceInspectorMoveWithOptions:", [.object(Self.moveOptions(.next))], expectsReply: false)
        }
        try await connection.call("deviceSetAppMonitoringEnabled:", [.object(NSNumber(value: false))], expectsReply: false)
        return result
    }
}

/// `com.apple.accessibility.axAuditDaemon.remoteAXService`: listed as RemoteXPC, but it speaks DTX
/// straight away on the raw connection.
public enum AXRemoteService {
    public static let serviceName = "com.apple.accessibility.axAuditDaemon.remoteAXService"
}
