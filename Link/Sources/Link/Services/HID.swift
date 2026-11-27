import Foundation

/// HID reports in the layouts the device's `dtuhidd` takes for its host-driven surfaces.
public enum HIDReport {
    public static let digitizerLength = 58
    public static let keyboardLength = 39
    public static let maxContacts = 5

    public struct Contact: Equatable {
        /// 0 to 31. Apple's own client uses 2 for a single finger.
        public var identity: UInt8
        public var touching: Bool
        /// Position as a fraction of the screen, 0 to 1 from the top left.
        public var x: Double
        public var y: Double

        public init(identity: UInt8 = 2, touching: Bool, x: Double, y: Double) {
            self.identity = identity
            self.touching = touching
            self.x = x
            self.y = y
        }
    }

    static func unit16(_ fraction: Double) -> UInt16 {
        UInt16((min(max(fraction, 0), 1) * 65535).rounded())
    }

    /// The touchscreen report (report id 9): contact count, maximum contacts, five 5-byte contact
    /// slots (state byte, then x and y as little-endian 0...65535), a per-contact identity byte
    /// at 40 + slot, and an optional timestamp.
    public static func digitizer(_ contacts: [Contact], timestamp: UInt64 = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: digitizerLength)
        bytes[0] = 0x09
        bytes[1] = UInt8(min(contacts.count, maxContacts))
        bytes[2] = UInt8(maxContacts)
        for (slot, contact) in contacts.prefix(maxContacts).enumerated() {
            let base = 3 + 5 * slot
            bytes[base] = (contact.identity & 0x1f) | (contact.touching ? 0xc0 : 0)
            let x = unit16(contact.x), y = unit16(contact.y)
            bytes[base + 1] = UInt8(x & 0xff)
            bytes[base + 2] = UInt8(x >> 8)
            bytes[base + 3] = UInt8(y & 0xff)
            bytes[base + 4] = UInt8(y >> 8)
            bytes[40 + slot] = contact.identity
        }
        if timestamp != 0 {
            for i in 0..<6 { bytes[45 + i] = UInt8((timestamp >> (8 * UInt64(i))) & 0xff) }
        }
        return Data(bytes)
    }

    /// The keyboard report (report id 1): a bitmap of every pressed usage on the keyboard page,
    /// usage `u` at bit `u % 8` of byte `1 + u / 8`.
    public static func keyboard(pressed usages: Set<UInt8>) -> Data {
        var bytes = [UInt8](repeating: 0, count: keyboardLength)
        bytes[0] = 0x01
        for usage in usages where Int(usage) < 240 {
            bytes[1 + Int(usage) / 8] |= 1 << (usage % 8)
        }
        return Data(bytes)
    }
}

/// US-layout keyboard usages (HID usage page 7) for typed characters.
public enum KeyboardLayout {
    public static let leftShift: UInt8 = 0xe1
    public static let leftGUI: UInt8 = 0xe3
    public static let returnKey: UInt8 = 0x28
    public static let deleteKey: UInt8 = 0x2a

    public struct Stroke: Equatable {
        public var usage: UInt8
        public var shift: Bool
    }

    private static let unshifted: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { map[c] = 0x04 + UInt8(i) }
        for (i, c) in "1234567890".enumerated() { map[c] = 0x1e + UInt8(i) }
        let rest: [(Character, UInt8)] = [
            ("\n", 0x28), ("\t", 0x2b), (" ", 0x2c), ("-", 0x2d), ("=", 0x2e), ("[", 0x2f), ("]", 0x30),
            ("\\", 0x31), (";", 0x33), ("'", 0x34), ("`", 0x35), (",", 0x36), (".", 0x37), ("/", 0x38),
        ]
        for (c, u) in rest { map[c] = u }
        return map
    }()

    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "~": "`", "<": ",", ">": ".", "?": "/",
    ]

    public static func stroke(for character: Character) -> Stroke? {
        if let usage = unshifted[character] { return Stroke(usage: usage, shift: false) }
        if character.isUppercase, let lower = character.lowercased().first, let usage = unshifted[lower], lower != character {
            return Stroke(usage: usage, shift: true)
        }
        if let base = shifted[character], let usage = unshifted[base] { return Stroke(usage: usage, shift: true) }
        return nil
    }

    /// The keyboard reports that type `text`, each one the full set of keys held at that moment.
    /// Characters with no key on a US keyboard are returned separately.
    public static func reports(for text: String) -> (reports: [Data], untypeable: [Character]) {
        var reports: [Data] = []
        var untypeable: [Character] = []
        for character in text {
            guard let stroke = stroke(for: character) else {
                untypeable.append(character)
                continue
            }
            if stroke.shift {
                reports.append(HIDReport.keyboard(pressed: [leftShift]))
                reports.append(HIDReport.keyboard(pressed: [leftShift, stroke.usage]))
            } else {
                reports.append(HIDReport.keyboard(pressed: [stroke.usage]))
            }
            reports.append(HIDReport.keyboard(pressed: []))
        }
        return (reports, untypeable)
    }
}

/// The device's `com.apple.coredevice.hid.universalhidservice`: lists the HID surfaces the host
/// can drive and takes raw reports for them.
public struct UniversalHIDService {
    public static let serviceName = "com.apple.coredevice.hid.universalhidservice"
    public static let feature = "com.apple.coredevice.feature.remote.universalhidservice"
    public static let mainTouchscreenID: UInt64 = 0x101
    public static let keyboardID: UInt64 = 0x200

    public struct Descriptor {
        public var serviceID: UInt64
        public var product: String?
        public var primaryUsagePage: Int?
        public var primaryUsage: Int?
        public var displayUUID: String?
        public var raw: XPCDict

        public var isTouchscreen: Bool { primaryUsagePage == 0x0d && primaryUsage == 0x04 }
        public var isKeyboard: Bool { primaryUsagePage == 0x01 && primaryUsage == 0x06 }
    }

    public let connection: RemoteXPCConnection

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    public static func request(_ payload: XPCDict) -> XPCDict {
        ["messageType": "Request", "featureIdentifier": .string(feature), "payload": .dictionary(payload)]
    }

    public static func sendMessage(report: Data, serviceID: UInt64) -> XPCDict {
        request(["send": ["_0": .data(report), "_1": .uint64(serviceID)]])
    }

    public static let connectedServicesMessage = request(["connectedServices": .dictionary(XPCDict())])

    public static func resetGestureMessage(serviceID: UInt64) -> XPCDict {
        request(["resetGestureState": ["_0": .uint64(serviceID)]])
    }

    static func unsigned(_ object: XPCObject?) -> UInt64? {
        switch object {
        case .uint64(let u): return u
        case .int64(let i): return i >= 0 ? UInt64(i) : nil
        default: return nil
        }
    }

    public static func descriptors(from reply: XPCDict) -> [Descriptor] {
        let list = reply["connectedServices"]?.array ?? reply["payload"]?["connectedServices"]?.array ?? []
        return list.compactMap { item in
            guard let d = item.dictionary, let id = unsigned(d["_ServiceID"]) else { return nil }
            return Descriptor(serviceID: id, product: d["Product"]?.string, primaryUsagePage: d["PrimaryUsagePage"]?.int,
                              primaryUsage: d["PrimaryUsage"]?.int, displayUUID: d["displayUUID"]?.string ?? d["displayUUID"]?.uuid?.uuidString,
                              raw: d)
        }
    }

    public func connectedServices() async throws -> [Descriptor] {
        Self.descriptors(from: try await connection.request(Self.connectedServicesMessage))
    }

    public func send(_ report: Data, to serviceID: UInt64) async throws {
        try await connection.send(Self.sendMessage(report: report, serviceID: serviceID), wantingReply: false)
    }

    /// A tap at a point given as fractions of the screen.
    public func tap(x: Double, y: Double, hold: Double = 0.05, serviceID: UInt64 = mainTouchscreenID) async throws {
        try await send(HIDReport.digitizer([.init(touching: true, x: x, y: y)]), to: serviceID)
        try await Task.sleep(nanoseconds: UInt64(hold * 1e9))
        try await send(HIDReport.digitizer([.init(touching: false, x: x, y: y)]), to: serviceID)
    }

    /// A one-finger drag between two points given as fractions of the screen.
    public func swipe(from start: (Double, Double), to end: (Double, Double), duration: Double = 0.3, steps: Int = 12,
                      serviceID: UInt64 = mainTouchscreenID) async throws {
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let x = start.0 + (end.0 - start.0) * t, y = start.1 + (end.1 - start.1) * t
            try await send(HIDReport.digitizer([.init(touching: true, x: x, y: y)]), to: serviceID)
            try await Task.sleep(nanoseconds: UInt64(duration / Double(steps) * 1e9))
        }
        try await send(HIDReport.digitizer([.init(touching: false, x: end.0, y: end.1)]), to: serviceID)
    }

    /// Types text on a US layout and returns the characters that have no key.
    @discardableResult
    public func type(_ text: String, serviceID: UInt64 = keyboardID, interval: Double = 0.02) async throws -> [Character] {
        let (reports, untypeable) = KeyboardLayout.reports(for: text)
        for report in reports {
            try await send(report, to: serviceID)
            try await Task.sleep(nanoseconds: UInt64(interval * 1e9))
        }
        return untypeable
    }
}

/// The device's `com.apple.coredevice.hid.indigo`: hardware buttons and the Indigo digitizer events
/// the simulator also takes.
public struct IndigoHIDService {
    public static let serviceName = "com.apple.coredevice.hid.indigo"
    public static let buttonFeature = "com.apple.coredevice.feature.remote.hid.button"
    public static let digitizerFeature = "com.apple.coredevice.feature.remote.hid.digitizer"

    public enum Button {
        case home, lock, volumeUp, volumeDown

        public var usage: (page: UInt64, code: UInt64) {
            switch self {
            case .home: return (0x0c, 0x40)
            case .lock: return (0x0c, 0x30)
            case .volumeUp: return (0x0c, 0xe9)
            case .volumeDown: return (0x0c, 0xea)
            }
        }
    }

    public enum DigitizerPhase: Int64 {
        case down = 0, moved = 1, up = 2
    }

    public let connection: RemoteXPCConnection

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    /// `state` is 1 for pressed, 2 for released.
    public static func buttonMessage(_ button: Button, state: UInt64) -> XPCDict {
        [
            "messageType": "IndigoButtonEvent",
            "payload": ["state": .uint64(state), "usagePage": .uint64(button.usage.page), "usageCode": .uint64(button.usage.code)],
            "featureIdentifier": .string(buttonFeature),
        ]
    }

    /// A digitizer event at a point given as fractions of the screen.
    public static func digitizerMessage(x: Double, y: Double, phase: DigitizerPhase) -> XPCDict {
        [
            "messageType": "IndigoDigitizerEvent",
            "payload": [
                "pointOne": ["x": .double(x), "y": .double(y)],
                "eventType": .int64(phase.rawValue),
                "edge": .int64(0),
                "target": .int64(0),
            ],
            "featureIdentifier": .string(digitizerFeature),
        ]
    }

    public func press(_ button: Button, hold: Double = 0.1) async throws {
        try await connection.send(Self.buttonMessage(button, state: 1), wantingReply: false)
        try await Task.sleep(nanoseconds: UInt64(hold * 1e9))
        try await connection.send(Self.buttonMessage(button, state: 2), wantingReply: false)
    }

    public func tap(x: Double, y: Double, hold: Double = 0.05) async throws {
        try await connection.send(Self.digitizerMessage(x: x, y: y, phase: .down), wantingReply: false)
        try await Task.sleep(nanoseconds: UInt64(hold * 1e9))
        try await connection.send(Self.digitizerMessage(x: x, y: y, phase: .up), wantingReply: false)
    }
}
