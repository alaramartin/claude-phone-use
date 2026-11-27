import Foundation

/// Opens a byte stream to a TCP port on the device: Network.framework on the Mac,
/// the userspace TCP stack inside the tunnel on the phone.
public typealias DeviceDialer = (UInt16) async throws -> ByteStream

public enum CoreDeviceError: Error, CustomStringConvertible {
    case serviceNotListed(String)
    case featureNotListed(String)
    case failed(feature: String, code: Int?, description: String)
    case unexpectedReply(String, XPCDict)

    public var description: String {
        switch self {
        case .serviceNotListed(let name): return "the device doesn't list \(name)"
        case .featureNotListed(let feature): return "no listed service has the feature \(feature)"
        case .failed(let feature, let code, let text): return "\(feature) failed (code \(code.map(String.init) ?? "-")): \(text)"
        case .unexpectedReply(let what, let reply): return "unexpected reply to \(what): \(XPCObject.dictionary(reply))"
        }
    }
}

/// A RemoteXPC connection to one service the device's RSD lists.
public enum DeviceService {
    public static func connect(_ service: RSDService, dial: DeviceDialer, log: ((String) -> Void)? = nil) async throws -> RemoteXPCConnection {
        let stream = try await dial(service.port)
        let connection = RemoteXPCConnection(stream: stream)
        if let log { await connection.setLog(log) }
        do {
            try await connection.connect()
        } catch {
            await connection.close()
            throw error
        }
        return connection
    }

    public static func connect(named name: String, in info: RSDPeerInfo, dial: DeviceDialer, log: ((String) -> Void)? = nil) async throws -> RemoteXPCConnection {
        guard let service = info.service(name) else { throw CoreDeviceError.serviceNotListed(name) }
        return try await connect(service, dial: dial, log: log)
    }
}

/// The request envelope CoreDevice services on the device take, and how their replies come back.
public struct CoreDeviceRequest {
    /// The CoreDevice version the host claims. Device services compare it to what they support.
    public static var hostVersion = "642.15"
    public static var ddiProtocolVersion: Int64 = 2

    public var feature: String
    public var input: XPCDict
    public var deviceIdentifier: String
    public var invocationIdentifier: String

    /// The action identifier some features also take.
    public var action: String?

    public init(feature: String, input: XPCDict = [:], action: String? = nil, deviceIdentifier: String = UUID().uuidString,
                invocationIdentifier: String = UUID().uuidString) {
        self.feature = feature
        self.input = input
        self.action = action
        self.deviceIdentifier = deviceIdentifier
        self.invocationIdentifier = invocationIdentifier
    }

    public static func versionDictionary(_ version: String) -> XPCObject {
        let parts = version.split(separator: ".").compactMap { UInt64($0) }
        return [
            "components": .array(parts.map { .uint64($0) }),
            "originalComponentsCount": .int64(Int64(parts.count)),
            "stringValue": .string(version),
        ]
    }

    public var dictionary: XPCDict {
        var d = envelope
        if let action { d["CoreDevice.actionIdentifier"] = .string(action) }
        return d
    }

    private var envelope: XPCDict {
        [
            "CoreDevice.CoreDeviceDDIProtocolVersion": .int64(Self.ddiProtocolVersion),
            "CoreDevice.action": .dictionary(XPCDict()),
            "CoreDevice.coreDeviceVersion": Self.versionDictionary(Self.hostVersion),
            "CoreDevice.deviceIdentifier": .string(deviceIdentifier),
            "CoreDevice.featureIdentifier": .string(feature),
            "CoreDevice.input": .dictionary(input),
            "CoreDevice.invocationIdentifier": .string(invocationIdentifier),
        ]
    }

    /// The streaming form: the input is wrapped with a side channel the device echoes on every reply.
    public func streamingDictionary(sideChannel: UUID) -> XPCDict {
        var d = dictionary
        d["CoreDevice.input"] = [
            "actualInput": .dictionary(input),
            "streamProxy": ["sideChannel": .uuid(sideChannel)],
        ]
        return d
    }

    /// The output of a reply, or the error it carries.
    public static func output(of reply: XPCDict, feature: String) throws -> XPCObject {
        if let error = reply["CoreDevice.error"]?.dictionary {
            let info = error["userInfo"]?.dictionary
            let text = info?["NSLocalizedDescription"]?.string ?? XPCDescribe.render(.dictionary(error), indent: 0)
            throw CoreDeviceError.failed(feature: feature, code: error["code"]?.int, description: text)
        }
        guard let output = reply["CoreDevice.output"] else { throw CoreDeviceError.unexpectedReply(feature, reply) }
        return output
    }
}

extension RemoteXPCConnection {
    /// Invokes a CoreDevice feature and returns its output.
    public func invoke(_ request: CoreDeviceRequest, timeout: Double = 15) async throws -> XPCObject {
        let reply = try await self.request(request.dictionary, timeout: timeout)
        return try CoreDeviceRequest.output(of: reply, feature: request.feature)
    }

    /// Invokes a streaming CoreDevice feature and collects every element it pushes.
    public func invokeStreaming(_ request: CoreDeviceRequest, timeout: Double = 30) async throws -> [XPCObject] {
        try await send(request.streamingDictionary(sideChannel: UUID()), wantingReply: true)
        var elements: [XPCObject] = []
        while true {
            let reply = try await receiveDictionary(timeout: timeout)
            if reply["CoreDevice.error"] != nil { _ = try CoreDeviceRequest.output(of: reply, feature: request.feature) }
            switch reply["CoreDevice.XPCMessageKey.sideChannelStatus"]?.string {
            case "pushing":
                elements += reply["elements"]?.array ?? []
            case "finishStreaming":
                return elements
            case "receivedError":
                throw CoreDeviceError.unexpectedReply(request.feature, reply)
            default:
                if let output = reply["CoreDevice.output"] { return [output] }
                throw CoreDeviceError.unexpectedReply(request.feature, reply)
            }
        }
    }
}
