import CoreGraphics
import Foundation

/// The element handle the device's accessibility translator hands out and takes back.
@objc(LinkAXPTranslationObject)
public final class AXPTranslation: NSObject, NSCoding {
    public var pid: Int32 = 0
    /// Kept exactly as the device sent it: the 64-bit pattern identifies the element.
    public var objectID: NSNumber?
    public var isApplicationElement = false
    public var didPopulateAppInfo = false
    public var bridgeDelegateToken: Any?
    public var rawElementData: Data?

    public override init() {}

    public init(pid: Int32, objectID: UInt64 = 0, isApplicationElement: Bool = false) {
        self.pid = pid
        self.objectID = NSNumber(value: objectID)
        self.isApplicationElement = isApplicationElement
    }

    public func encode(with coder: NSCoder) {
        coder.encode(pid, forKey: "pid")
        coder.encode(objectID, forKey: "objectID")
        coder.encode(isApplicationElement, forKey: "isApplicationElement")
        coder.encode(didPopulateAppInfo, forKey: "didPopuldateAppInfo")
        if let bridgeDelegateToken { coder.encode(bridgeDelegateToken, forKey: "bridgeDelegateToken") }
        if let rawElementData { coder.encode(rawElementData, forKey: "rawElementData") }
    }

    public required init?(coder: NSCoder) {
        pid = coder.containsValue(forKey: "pid") ? Int32(truncatingIfNeeded: AXPCoding.integer(coder, "pid")) : 0
        objectID = coder.decodeObject(forKey: "objectID") as? NSNumber
        if objectID == nil, coder.containsValue(forKey: "objectID") { objectID = NSNumber(value: coder.decodeInt64(forKey: "objectID")) }
        isApplicationElement = coder.decodeBool(forKey: "isApplicationElement")
        didPopulateAppInfo = coder.decodeBool(forKey: "didPopuldateAppInfo")
        bridgeDelegateToken = coder.decodeObject(forKey: "bridgeDelegateToken")
        rawElementData = coder.decodeObject(forKey: "rawElementData") as? Data
    }

    /// Identifies the element for de-duplication.
    public var key: String { "\(pid):\(objectID?.uint64Value ?? 0):\(rawElementData?.base64EncodedString() ?? "")" }
}

/// A request to the translator.
@objc(LinkAXPTranslatorRequest)
public final class AXPRequest: NSObject, NSCoding {
    public var requestType: Int
    public var attributeType: Int
    public var actionType: Int
    public var clientType: Int
    public var parameters: NSDictionary?
    public var translation: AXPTranslation?

    public init(requestType: Int, attributeType: Int = 0, actionType: Int = 0, clientType: Int = 0,
                parameters: NSDictionary? = nil, translation: AXPTranslation? = nil) {
        self.requestType = requestType
        self.attributeType = attributeType
        self.actionType = actionType
        self.clientType = clientType
        self.parameters = parameters
        self.translation = translation
    }

    public func encode(with coder: NSCoder) {
        coder.encode(requestType, forKey: "requestType")
        coder.encode(attributeType, forKey: "attributeType")
        coder.encode(actionType, forKey: "actionType")
        coder.encode(clientType, forKey: "clientType")
        if let parameters { coder.encode(parameters, forKey: "parameters") }
        if let translation { coder.encode(translation, forKey: "translation") }
    }

    public required init?(coder: NSCoder) {
        requestType = AXPCoding.integer(coder, "requestType")
        attributeType = AXPCoding.integer(coder, "attributeType")
        actionType = AXPCoding.integer(coder, "actionType")
        clientType = AXPCoding.integer(coder, "clientType")
        parameters = coder.decodeObject(forKey: "parameters") as? NSDictionary
        translation = coder.decodeObject(forKey: "translation") as? AXPTranslation
    }
}

/// The translator's answer.
@objc(LinkAXPTranslatorResponse)
public final class AXPResponse: NSObject, NSCoding {
    public var error: Int = 0
    public var attribute: Int = 0
    public var associatedRequestType: Int = 0
    public var resultData: Any?
    public var associatedTranslationObject: AXPTranslation?

    public init(error: Int = 0, associatedRequestType: Int, resultData: Any?, associatedTranslationObject: AXPTranslation? = nil) {
        self.error = error
        self.associatedRequestType = associatedRequestType
        self.resultData = resultData
        self.associatedTranslationObject = associatedTranslationObject
    }

    public func encode(with coder: NSCoder) {
        coder.encode(error, forKey: "error")
        coder.encode(attribute, forKey: "attribute")
        coder.encode(associatedRequestType, forKey: "associatedRequestType")
        if let resultData { coder.encode(resultData, forKey: "resultData") }
        if let associatedTranslationObject { coder.encode(associatedTranslationObject, forKey: "associatedTranslationObject") }
    }

    public required init?(coder: NSCoder) {
        error = AXPCoding.integer(coder, "error")
        attribute = AXPCoding.integer(coder, "attribute")
        associatedRequestType = AXPCoding.integer(coder, "associatedRequestType")
        resultData = coder.decodeObject(forKey: "resultData")
        associatedTranslationObject = coder.decodeObject(forKey: "associatedTranslationObject") as? AXPTranslation
    }
}

/// An object of a class this side doesn't know, kept with whatever common keys it has.
@objc(LinkArchivedObject)
public final class ArchivedObject: NSObject, NSCoding {
    public var fields: [String: Any] = [:]

    public func encode(with coder: NSCoder) {}

    public required init?(coder: NSCoder) {
        for key in ["NSString", "NS.string", "NS.bytes", "NS.objects", "NS.keys", "NSAttributes", "value", "string"] where coder.containsValue(forKey: key) {
            if let v = coder.decodeObject(forKey: key) { fields[key] = v }
        }
    }

    public override var description: String { "ArchivedObject\(fields)" }

    public var text: String? { (fields["NSString"] as? String) ?? (fields["NS.string"] as? String) ?? (fields["string"] as? String) }
}

public enum AXPCoding {
    /// Reads an integer that may have been written inline or as an NSNumber object.
    static func integer(_ coder: NSCoder, _ key: String) -> Int {
        guard coder.containsValue(forKey: key) else { return 0 }
        if let n = coder.decodeObject(forKey: key) as? NSNumber { return n.intValue }
        return Int(coder.decodeInt64(forKey: key))
    }

    final class Substitute: NSObject, NSKeyedUnarchiverDelegate {
        func unarchiver(_ unarchiver: NSKeyedUnarchiver, cannotDecodeObjectOfClassName name: String, originalClasses classNames: [String]) -> AnyClass? {
            ArchivedObject.self
        }
    }

    public static func archive(_ object: Any) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.outputFormat = .binary
        archiver.setClassName("AXPTranslatorRequest", for: AXPRequest.self)
        archiver.setClassName("AXPTranslationObject", for: AXPTranslation.self)
        archiver.setClassName("AXPTranslatorResponse", for: AXPResponse.self)
        archiver.encode(object, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    public static func unarchive(_ data: Data) -> Any? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        let substitute = Substitute()
        unarchiver.delegate = substitute
        unarchiver.setClass(AXPRequest.self, forClassName: "AXPTranslatorRequest")
        unarchiver.setClass(AXPTranslation.self, forClassName: "AXPTranslationObject")
        unarchiver.setClass(AXPResponse.self, forClassName: "AXPTranslatorResponse")
        defer { unarchiver.finishDecoding() }
        return withExtendedLifetime(substitute) { unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) }
    }

    public static func point(_ p: CGPoint) -> NSValue {
        #if os(macOS)
        return NSValue(point: p)
        #else
        var value = p
        return NSValue(bytes: &value, objCType: "{CGPoint=dd}")
        #endif
    }

    /// A CGRect out of an NSValue, or nil for anything else.
    public static func rect(_ value: Any?) -> CGRect? {
        guard let value = value as? NSValue else { return nil }
        let type = String(cString: value.objCType)
        guard type.contains("Rect") else { return nil }
        var rect = CGRect.null
        value.getValue(&rect, size: MemoryLayout<CGRect>.size)
        return rect
    }
}

/// `com.apple.accessibility.axAuditDaemon.remoteAXService`: the accessibility translator Xcode's
/// device tools use, over DTX on the raw connection. Requests and answers travel as archived data
/// through `processDataFromHost:` and `processDataFromRemoteDevice:`.
public final class AXTranslatorClient {
    public enum RequestType: Int {
        case application = 1, snapshot = 2, frontmostApplication = 4, attributes = 5, hitTest = 6, action = 7, setAttribute = 8
        case actionNames = 9, attributeNames = 10, bulk = 11
    }

    public enum Attribute: Int, CaseIterable {
        case label = 3, children = 8, frame = 21, identifier = 25, description = 33, role = 45, value = 53
    }

    public static let hostAPIVersion = 7

    /// One element with what the translator said about it.
    public struct Element {
        public var translation: AXPTranslation
        public var depth: Int
        public var label: String?
        public var identifier: String?
        public var value: String?
        public var descriptionText: String?
        public var role: Int?
        public var frame: CGRect?
        public var childCount: Int
    }

    public let connection: DTXConnection
    public var timeout: Double = 8

    public init(connection: DTXConnection) {
        self.connection = connection
    }

    public static func open(_ service: RSDService, dial: DeviceDialer, log: ((String) -> Void)? = nil) async throws -> (AXTranslatorClient, Any?) {
        let connection = DTXConnection(stream: try await dial(service.port))
        if let log { await connection.setLog(log) }
        await connection.answer("hostAPIVersion", with: NSNumber(value: hostAPIVersion))
        try await connection.start()
        _ = try await connection.waitForCapabilities()
        let version = try await connection.call("deviceAPIVersion")?.object
        let client = AXTranslatorClient(connection: connection)
        try? await connection.call("clientNeedsAccessibility:", [.object(NSNumber(value: true))], timeout: 3)
        return (client, version)
    }

    /// The DTX argument a request travels in: the archived request as NSData, archived again.
    public static func argument(for request: AXPRequest) -> DTXArgument {
        .object(AXPCoding.archive(request) as NSData)
    }

    /// The response inside a `processDataFromRemoteDevice:` call, if that's what `message` is.
    public static func response(in message: DTXMessage) -> AXPResponse? {
        guard message.selector == "processDataFromRemoteDevice:", let argument = message.arguments.first else { return nil }
        if let data = argument.object as? Data { return AXPCoding.unarchive(data) as? AXPResponse }
        if case .buffer(let raw) = argument, let direct = AXPCoding.unarchive(raw) as? AXPResponse { return direct }
        return nil
    }

    /// Sends one request and waits for the answer of the same type. Bulk pushes are skipped.
    public func send(_ request: AXPRequest) async throws -> AXPResponse {
        try await connection.call("processDataFromHost:", [Self.argument(for: request)], timeout: timeout)
        return try await withTimeout(timeout, "the translator's answer to request type \(request.requestType)") {
            while true {
                let message = try await self.connection.incoming.next()
                guard let response = Self.response(in: message) else { continue }
                if response.associatedRequestType == RequestType.bulk.rawValue { continue }
                if response.associatedRequestType != 0 && response.associatedRequestType != request.requestType { continue }
                return response
            }
        }
    }

    static func translation(in response: AXPResponse) -> AXPTranslation? {
        (response.resultData as? AXPTranslation) ?? response.associatedTranslationObject
    }

    public func application(pid: Int32) async throws -> AXPTranslation? {
        Self.translation(in: try await send(AXPRequest(requestType: RequestType.application.rawValue, parameters: ["pid": NSNumber(value: pid)])))
    }

    public func frontmostApplication(displayID: Int = 0) async throws -> AXPTranslation? {
        Self.translation(in: try await send(AXPRequest(requestType: RequestType.frontmostApplication.rawValue, parameters: ["displayId": NSNumber(value: displayID)])))
    }

    public func hitTest(_ point: CGPoint, displayID: Int = 0) async throws -> AXPTranslation? {
        Self.translation(in: try await send(AXPRequest(requestType: RequestType.hitTest.rawValue,
                                                       parameters: ["point": AXPCoding.point(point), "displayId": NSNumber(value: displayID)])))
    }

    public static func attributesRequest(_ attributes: [Attribute], of element: AXPTranslation) -> AXPRequest {
        AXPRequest(requestType: RequestType.attributes.rawValue,
                   parameters: ["attributes": attributes.map { NSNumber(value: $0.rawValue) } as NSArray], translation: element)
    }

    /// Attribute values by attribute id, from a type-5 answer.
    public static func values(in response: AXPResponse) -> [Int: Any] {
        var out: [Int: Any] = [:]
        func absorb(_ object: Any?) {
            if let d = object as? [AnyHashable: Any] {
                for (key, value) in d {
                    if let n = key as? NSNumber { out[n.intValue] = value } else if let s = key as? String, let n = Int(s) { out[n] = value } else { absorb(value) }
                }
            } else if let a = object as? [Any] {
                a.forEach(absorb)
            }
        }
        absorb(response.resultData)
        return out
    }

    static func text(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let a = value as? NSAttributedString { return a.string }
        if let o = value as? ArchivedObject { return o.text }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    public static func element(_ translation: AXPTranslation, depth: Int, values: [Int: Any]) -> (Element, [AXPTranslation]) {
        let children = (values[Attribute.children.rawValue] as? [Any])?.compactMap { $0 as? AXPTranslation } ?? []
        let element = Element(translation: translation, depth: depth,
                              label: text(values[Attribute.label.rawValue]), identifier: text(values[Attribute.identifier.rawValue]),
                              value: text(values[Attribute.value.rawValue]), descriptionText: text(values[Attribute.description.rawValue]),
                              role: (values[Attribute.role.rawValue] as? NSNumber)?.intValue,
                              frame: AXPCoding.rect(values[Attribute.frame.rawValue]), childCount: children.count)
        return (element, children)
    }

    /// Walks the element tree from `root`, depth first, reading each element's attributes.
    public func tree(from root: AXPTranslation, attributes: [Attribute] = [.children, .frame, .description, .label, .identifier, .value, .role],
                     maxDepth: Int = 40, maxElements: Int = 600) async throws -> [Element] {
        var result: [Element] = []
        var seen = Set<String>()
        var stack: [(AXPTranslation, Int)] = [(root, 0)]
        while let (node, depth) = stack.popLast(), result.count < maxElements {
            guard seen.insert(node.key).inserted else { continue }
            let response = try await send(Self.attributesRequest(attributes, of: node))
            let (element, children) = Self.element(node, depth: depth, values: Self.values(in: response))
            result.append(element)
            if depth < maxDepth { stack.append(contentsOf: children.reversed().map { ($0, depth + 1) }) }
        }
        return result
    }

    public func close() async {
        try? await connection.call("clientNeedsAccessibility:", [.object(NSNumber(value: false))], timeout: 2)
        await connection.close()
    }
}
