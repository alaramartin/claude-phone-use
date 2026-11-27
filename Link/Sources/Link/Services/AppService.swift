import Foundation

/// The device's `com.apple.coredevice.appservice`: installed apps, processes and launching.
public struct AppService {
    public static let serviceName = "com.apple.coredevice.appservice"
    public static let listApps = "com.apple.coredevice.feature.listapps"
    public static let streamAppList = "com.apple.coredevice.feature.streamapplist"
    public static let listProcesses = "com.apple.coredevice.feature.listprocesses"
    public static let launchApplication = "com.apple.coredevice.feature.launchapplication"

    public struct App: Equatable {
        public var bundleIdentifier: String
        public var name: String?
        public var version: String?
        public var isRemovable: Bool?
        public var raw: XPCDict
    }

    public let connection: RemoteXPCConnection
    public let features: [String]

    public init(connection: RemoteXPCConnection, features: [String] = []) {
        self.connection = connection
        self.features = features
    }

    public static func listAppsInput(includeHidden: Bool = true, includeInternal: Bool = true) -> XPCDict {
        [
            "includeAppClips": true,
            "includeRemovableApps": true,
            "includeHiddenApps": .bool(includeHidden),
            "includeInternalApps": .bool(includeInternal),
            "includeDefaultApps": true,
            "requireContainerAccess": false,
            "includeAppGroupIdentifiers": false,
            "includeContainerPaths": false,
        ]
    }

    public static func launchInput(bundleIdentifier: String, arguments: [String] = [], environment: [String: String] = [:],
                                   terminateExisting: Bool = false, startStopped: Bool = false) -> XPCDict {
        let emptyOptions = (try? PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)) ?? Data()
        var env = XPCDict()
        for (key, value) in environment.sorted(by: { $0.key < $1.key }) { env[key] = .string(value) }
        return [
            "applicationSpecifier": ["bundleIdentifier": ["_0": .string(bundleIdentifier)]],
            "options": [
                "arguments": .array(arguments.map { .string($0) }),
                "environmentVariables": .dictionary(env),
                "standardIOUsesPseudoterminals": true,
                "startStopped": .bool(startStopped),
                "terminateExisting": .bool(terminateExisting),
                "user": ["shortName": "mobile"],
                "platformSpecificOptions": .data(emptyOptions),
            ],
            "standardIOIdentifiers": .dictionary(XPCDict()),
        ]
    }

    public static func app(from object: XPCObject) -> App? {
        guard let d = object.dictionary, let id = d["bundleIdentifier"]?.string else { return nil }
        return App(bundleIdentifier: id, name: d["name"]?.string, version: d["version"]?.string,
                   isRemovable: d["isRemovable"]?.bool, raw: d)
    }

    public func apps() async throws -> [App] {
        let objects: [XPCObject]
        if features.contains(Self.streamAppList) {
            objects = try await connection.invokeStreaming(CoreDeviceRequest(feature: Self.streamAppList, input: Self.listAppsInput()))
        } else {
            let output = try await connection.invoke(CoreDeviceRequest(feature: Self.listApps, input: Self.listAppsInput()))
            objects = output.array ?? []
        }
        return objects.compactMap(Self.app(from:)).sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    public func processes() async throws -> [XPCObject] {
        let output = try await connection.invoke(CoreDeviceRequest(feature: Self.listProcesses))
        return output["processTokens"]?.array ?? []
    }

    /// Launches (or brings forward) an app. Returns the output, which names the launched process.
    public func launch(_ bundleIdentifier: String, terminateExisting: Bool = false) async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.launchApplication,
                                                      input: Self.launchInput(bundleIdentifier: bundleIdentifier, terminateExisting: terminateExisting)))
    }
}

/// The device's `com.apple.coredevice.deviceinfo`: device, display and lock state.
public struct DeviceInfoService {
    public static let serviceName = "com.apple.coredevice.deviceinfo"
    public static let getDisplayInfo = "com.apple.coredevice.feature.getdisplayinfo"
    public static let getLockState = "com.apple.coredevice.feature.getlockstate"

    public let connection: RemoteXPCConnection

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    public func displayInfo() async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.getDisplayInfo))
    }

    public func lockState() async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.getLockState))
    }

    /// The main display's size in points, from a display info reply: the first `bounds`
    /// (or `size`) dictionary with width and height found in it.
    public static func pointSize(in info: XPCObject) -> (width: Double, height: Double)? {
        func search(_ object: XPCObject) -> (Double, Double)? {
            switch object {
            case .dictionary(let d):
                for key in ["bounds", "size"] {
                    if let box = d[key] {
                        if let w = box["width"]?.double, let h = box["height"]?.double { return (w, h) }
                        if let size = box["size"], let w = size["width"]?.double, let h = size["height"]?.double { return (w, h) }
                    }
                }
                for (_, value) in d { if let found = search(value) { return found } }
                return nil
            case .array(let items):
                for item in items { if let found = search(item) { return found } }
                return nil
            default:
                return nil
            }
        }
        return search(info)
    }
}
