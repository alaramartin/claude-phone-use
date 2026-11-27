import Foundation

/// The device's `com.apple.coredevice.screencaptureservice`: a screenshot taken by the system
/// without the on-screen flash.
public struct ScreenCaptureService {
    public static let serviceName = "com.apple.coredevice.screencaptureservice"
    public static let feature = "com.apple.coredevice.feature.capturescreenshot"
    public static let action = "com.apple.coredevice.action.capturescreenshot"

    public struct Screenshot {
        public var image: Data
        public var format: String?
        public var displayUniqueID: String?
    }

    public let connection: RemoteXPCConnection

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    /// Without a display id the device captures its primary display.
    public static func input(displayUniqueID: String? = nil, format: String = "png") -> XPCDict {
        var d: XPCDict = ["requestedFormat": .string(format)]
        if let displayUniqueID { d["displayUniqueID"] = .string(displayUniqueID) }
        return d
    }

    public static func screenshot(from output: XPCObject) throws -> Screenshot {
        switch output["image"] {
        case .data(let image)?:
            return Screenshot(image: image, format: output["imageFormat"]?.string, displayUniqueID: output["displayUniqueID"]?.string)
        case .fileTransfer(let id, _)?:
            throw MediaStreamError.badReply("the image came as file transfer \(id) on a separate stream: \(output)")
        default:
            throw MediaStreamError.badReply("no image in \(output)")
        }
    }

    public func capture(displayUniqueID: String? = nil) async throws -> Screenshot {
        let output = try await connection.invoke(CoreDeviceRequest(feature: Self.feature, input: Self.input(displayUniqueID: displayUniqueID),
                                                                   action: Self.action), timeout: 20)
        return try Self.screenshot(from: output)
    }
}
