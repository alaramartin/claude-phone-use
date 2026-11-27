import Foundation
import ObjectiveC

public enum MediaStreamError: Error, CustomStringConvertible {
    case noNegotiator(String)
    case badOffer
    case badReply(String)

    public var description: String {
        switch self {
        case .noNegotiator(let why): return "no AVConference negotiator: \(why)"
        case .badOffer: return "the stream offer is not a property list"
        case .badReply(let why): return "unexpected media stream reply: \(why)"
        }
    }
}

/// The `negotiatorOffer` a host sends to start a media stream: a binary property list holding the
/// host's endpoint info, the negotiator mode, a call id and a zlib-compressed media description.
public enum MediaStreamOffer {
    public static let videoMode = 5
    public static let audioMode = 6

    /// Asks the system's AVConference framework, which Xcode's CoreDevice uses for the same offer.
    public static func fromAVConference(mode: Int = videoMode) throws -> Data {
        _ = dlopen("/System/Library/PrivateFrameworks/AVConference.framework/AVConference", RTLD_NOW)
        guard let cls = NSClassFromString("AVCMediaStreamNegotiator") as? NSObject.Type else {
            throw MediaStreamError.noNegotiator("AVCMediaStreamNegotiator is not loaded")
        }
        typealias Initializer = @convention(c) (AnyObject, Selector, Int, AnyObject?, UnsafeMutablePointer<NSError?>?) -> AnyObject?
        let selector = NSSelectorFromString("initWithMode:options:error:")
        guard class_getInstanceMethod(cls, selector) != nil, let imp = class_getMethodImplementation(cls, selector),
              let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else {
            throw MediaStreamError.noNegotiator("initWithMode:options:error: is missing")
        }
        let options: NSDictionary = [
            "AVCMediaStreamNegotiatorAccessNetworkType": 1,
            "AVCMediaStreamNegotiatorTransportProtocolType": 2,
        ]
        var error: NSError?
        let initialize = unsafeBitCast(imp, to: Initializer.self)
        guard let negotiator = initialize(allocated, selector, mode, options, &error) else {
            throw MediaStreamError.noNegotiator(error.map { "\($0)" } ?? "init returned nil")
        }
        guard let offer = (negotiator as? NSObject)?.value(forKey: "offer") as? Data, !offer.isEmpty else {
            throw MediaStreamError.noNegotiator("the negotiator made no offer")
        }
        return offer
    }

    /// A video offer AVConference made on the Mac (macOS 26, AVConference 2205.3.1), for hosts where the
    /// framework can't be loaded. Each use gets a fresh call id.
    public static let recordedVideo = Data(base64Encoded: """
        YnBsaXN0MDDUAQIDBAUGBwhfECZhdmNNZWRpYVN0cmVhbU9wdGlvblJlbW90ZUVuZHBvaW50SW5mb18QHGF2Y01lZGlhU3RyZWFt\
        TmVnb3RpYXRvck1vZGVfECFhdmNNZWRpYVN0cmVhbU5lZ290aWF0b3JNZWRpYUJsb2JfEBphdmNNZWRpYVN0cmVhbU9wdGlvbkNh\
        bGxJRE8QHggAEAEaB01hYzE0LDciCDIyMDUuMy4xKgUyNUY3MRAFTxDKeNrjYBRg1Krn2H90Wj+nAIOUPUe1EBcHUEzicDuzAgOY\
        zYTExiIuxenmE2wdHG5laK3AKKXHkYJToQBIYViQo6uVAVQ9nwWjg30CoxFvWGZyalF+pYKhnrmegQODFyfHK3kBBomGBkYvbg4G\
        gQMXHyoDOQpgTsOtI5xADpsXF4izpVNYoiEBItF3TgYoIeDFyiEg0AJVfOi6PlDMASjGIvDECCI2+x0TUIwDKMYosJopo+HDmxtX\
        t3y5+Y6xgKmBkWECIyMA/KhCVV8QJEMzNDQwQ0EyLURGNzYtNDBDQi1BMjM3LTc2MDgyNTFENTIxNwAIABEAOgBZAH0AmgC7AL0B\
        igAAAAAAAAIBAAAAAAAAAAkAAAAAAAAAAAAAAAAAAAGx
        """)!

    public static func withCallID(_ offer: Data, _ callID: UUID = UUID()) throws -> Data {
        guard var plist = fields(offer) else {
            throw MediaStreamError.badOffer
        }
        plist["avcMediaStreamOptionCallID"] = callID.uuidString
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    /// AVConference's offer if the framework loads here, else the recorded one.
    public static func video() -> (offer: Data, source: String) {
        if let offer = try? fromAVConference() { return (offer, "AVConference") }
        return ((try? withCallID(recordedVideo)) ?? recordedVideo, "recorded")
    }

    public static func fields(_ offer: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: offer, format: nil) as? [String: Any]
    }
}

/// The device's `com.apple.coredevice.displayservice`: screen and audio streams to the host.
public struct DisplayService {
    public static let serviceName = "com.apple.coredevice.displayservice"
    public static let startFeature = "com.apple.coredevice.feature.startmediastream"
    public static let stopFeature = "com.apple.coredevice.feature.stopmediastream"
    public static let supportFeature = "com.apple.coredevice.feature.getmediasupportinfo"
    public static let statusFeature = "com.apple.coredevice.feature.getmediastreamserverstatus"
    public static let startAction = "com.apple.coredevice.action.mediastreamstart"
    public static let stopAction = "com.apple.coredevice.action.mediastreamstop"
    public static let supportAction = "com.apple.coredevice.action.mediastreamgetsupportinfo"
    public static let statusAction = "com.apple.coredevice.action.mediastreamstatus"
    /// The client feature bits devicectl sends.
    public static let defaultClientFeatures: UInt64 = 140

    /// What the device answered a video start with.
    public struct Started {
        /// The device's RTCP port, where receiver reports go.
        public var rtcpPort: UInt16?
        /// The device's RTP sending port.
        public var senderPort: UInt16?
        /// The SSRC the device sends with.
        public var deviceSSRC: UInt32?
        /// The SSRC the device expects from the host.
        public var hostSSRC: UInt32?
        public var answer: Data?
        public var raw: XPCObject
    }

    public let connection: RemoteXPCConnection

    public init(connection: RemoteXPCConnection) {
        self.connection = connection
    }

    /// Options are typed values keyed by their type's name, the way CoreDevice's codable storage writes them.
    public static func videoStartInput(offer: Data, receiverIP: String, receiverPort: UInt16, senderIP: String,
                                       displayID: Int64 = 1, sessionID: UUID = UUID(), timeout: UInt64 = 20,
                                       clientFeatures: UInt64 = defaultClientFeatures) -> XPCDict {
        [
            "clientSupportedFeatures": .uint64(clientFeatures),
            "direction": "output",
            "negotiatorOffer": .data(offer),
            "options": [
                "AVCMediaStreamNegotiatorAccessNetworkType": ["int": .int64(1)],
                "AVCMediaStreamNegotiatorTransportProtocolType": ["int": .int64(2)],
                "CoreDeviceVideoDisplayMode": ["string": "DisplayByID"],
                "VideoStreamForDisplayID": ["int": .int64(displayID)],
                "avcMediaStreamOptionClientSessionID": ["uuid": .uuid(sessionID)],
            ],
            "receiverIP": .string(receiverIP),
            "receiverPort": .uint64(UInt64(receiverPort)),
            "senderIP": .string(senderIP),
            "timeout": .uint64(timeout),
            "type": "video",
        ]
    }

    static func find(_ key: String, in object: XPCObject) -> XPCObject? {
        switch object {
        case .dictionary(let d):
            if let v = d[key] { return v }
            for (_, value) in d { if let found = find(key, in: value) { return found } }
        case .array(let items):
            for item in items { if let found = find(key, in: item) { return found } }
        default:
            break
        }
        return nil
    }

    /// A number from a value that may be wrapped in a typed `{int: …}` / `{uint: …}` box.
    static func number(_ object: XPCObject?) -> Int? {
        guard let object else { return nil }
        if let n = object.int { return n }
        for key in ["int", "uint"] { if let n = object[key]?.int { return n } }
        return nil
    }

    public static func started(from output: XPCObject) -> Started {
        let config = find("streamConfig", in: output) ?? output
        let sender = find("sender", in: output)
        let senderPort = number(sender?["port"]) ?? number(sender?["Port"]) ?? number(sender)
        return Started(
            rtcpPort: number(find("SourcePort", in: config)).flatMap { UInt16(exactly: $0) },
            senderPort: senderPort.flatMap { UInt16(exactly: $0) },
            deviceSSRC: number(find("LocalSSRC", in: config)).map { UInt32(truncatingIfNeeded: $0) },
            hostSSRC: number(find("RemoteSSRC", in: config)).map { UInt32(truncatingIfNeeded: $0) },
            answer: find("negotiatorAnswer", in: output)?.data,
            raw: output
        )
    }

    public func supportInfo() async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.supportFeature, action: Self.supportAction))
    }

    public func status() async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.statusFeature, action: Self.statusAction))
    }

    public func startVideo(offer: Data, receiverIP: String, receiverPort: UInt16, senderIP: String, displayID: Int64 = 1) async throws -> Started {
        let input = Self.videoStartInput(offer: offer, receiverIP: receiverIP, receiverPort: receiverPort, senderIP: senderIP, displayID: displayID)
        let output = try await connection.invoke(CoreDeviceRequest(feature: Self.startFeature, input: input, action: Self.startAction), timeout: 25)
        return Self.started(from: output)
    }

    public func stopAll() async throws -> XPCObject {
        try await connection.invoke(CoreDeviceRequest(feature: Self.stopFeature, input: ["stopAll": true], action: Self.stopAction))
    }
}

/// The RTP fixed header (RFC 3550 section 5.1).
public struct RTPHeader: Equatable {
    public var payloadType: UInt8
    public var marker: Bool
    public var sequence: UInt16
    public var timestamp: UInt32
    public var ssrc: UInt32

    public static func parse(_ packet: Data) -> RTPHeader? {
        let b = [UInt8](packet.prefix(12))
        guard b.count == 12, b[0] >> 6 == 2 else { return nil }
        return RTPHeader(payloadType: b[1] & 0x7f, marker: b[1] & 0x80 != 0,
                         sequence: UInt16(b[2]) << 8 | UInt16(b[3]),
                         timestamp: UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7]),
                         ssrc: UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11]))
    }

    /// RTCP packet types 200 to 204 fall at 72 to 76 once the marker bit is masked off, inside 64...95,
    /// the range RFC 5761 keeps apart for demultiplexing RTP and RTCP on one port.
    public static func isRTCP(_ packet: Data) -> Bool {
        guard packet.count >= 2 else { return false }
        return (64...95).contains(packet[packet.startIndex + 1] & 0x7f)
    }
}

/// RTCP packets the host sends (RFC 3550 section 6).
public enum RTCP {
    /// A receiver report with one report block, followed by an SDES packet with an empty CNAME.
    public static func receiverReport(hostSSRC: UInt32, deviceSSRC: UInt32, extendedHighestSequence: UInt32,
                                      cumulativeLost: UInt32 = 0, fractionLost: UInt8 = 0) -> Data {
        var out = Data()
        out.append(0x81)
        out.append(201)
        out.appendBigEndian(UInt16(7))
        out.appendBigEndian(hostSSRC)
        out.appendBigEndian(deviceSSRC)
        out.append(fractionLost)
        out.append(UInt8((cumulativeLost >> 16) & 0xff))
        out.append(UInt8((cumulativeLost >> 8) & 0xff))
        out.append(UInt8(cumulativeLost & 0xff))
        out.appendBigEndian(extendedHighestSequence)
        out.appendBigEndian(UInt32(0))
        out.appendBigEndian(UInt32(0))
        out.appendBigEndian(UInt32(0))
        out.append(0x81)
        out.append(202)
        out.appendBigEndian(UInt16(2))
        out.appendBigEndian(hostSSRC)
        out.append(contentsOf: [0x01, 0x00, 0x00, 0x00])
        return out
    }
}

/// Counts what arrives on a media stream without decoding it, and sends the receiver reports
/// that keep the device sending.
public actor MediaStreamReceiver {
    public struct Counts: Equatable {
        public var rtpPackets = 0
        public var rtpBytes = 0
        public var rtcpPackets = 0
        public var frames = 0
        public var reportsSent = 0
        public var lastSequence: UInt16?
        public var cycles: UInt32 = 0
        public var deviceSSRC: UInt32?

        public var extendedHighestSequence: UInt32 { cycles << 16 | UInt32(lastSequence ?? 0) }
    }

    public let socket: DatagramSocket
    public private(set) var counts = Counts()
    private var rtcpPort: UInt16?
    private var hostSSRC: UInt32 = 0
    private var tasks: [Task<Void, Never>] = []
    public var log: ((String) -> Void)?

    public init(socket: DatagramSocket) {
        self.socket = socket
    }

    public func setLog(_ log: @escaping (String) -> Void) { self.log = log }

    /// Where receiver reports go and which SSRCs they carry, from the start reply.
    public func configure(_ started: DisplayService.Started) {
        rtcpPort = started.rtcpPort
        hostSSRC = started.hostSSRC ?? UInt32.random(in: 1...UInt32.max)
        if let device = started.deviceSSRC { counts.deviceSSRC = device }
    }

    /// Accounts for one datagram.
    public func take(_ packet: Data) {
        if RTPHeader.isRTCP(packet) {
            counts.rtcpPackets += 1
            return
        }
        guard let header = RTPHeader.parse(packet) else { return }
        counts.rtpPackets += 1
        counts.rtpBytes += packet.count
        if header.marker { counts.frames += 1 }
        if counts.deviceSSRC == nil { counts.deviceSSRC = header.ssrc }
        if let last = counts.lastSequence {
            if header.sequence < last && last - header.sequence > 0x8000 { counts.cycles += 1 }
            if header.sequence &- last < 0x8000 { counts.lastSequence = header.sequence }
        } else {
            counts.lastSequence = header.sequence
        }
    }

    /// The receiver report to send now, once RTP has arrived.
    public func nextReport() -> (Data, UInt16)? {
        guard let port = rtcpPort, counts.rtpPackets > 0, let device = counts.deviceSSRC else { return nil }
        return (RTCP.receiverReport(hostSSRC: hostSSRC, deviceSSRC: device, extendedHighestSequence: counts.extendedHighestSequence), port)
    }

    public func start(reportInterval: Double = 1) {
        let socket = self.socket
        tasks.append(Task {
            while !Task.isCancelled {
                guard let (packet, _) = try? await socket.receive() else { return }
                self.take(packet)
            }
        })
        tasks.append(Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(reportInterval * 1e9))
                if let (report, port) = self.nextReport() {
                    do {
                        try await socket.send(report, toPort: port)
                        self.reportSent()
                    } catch {
                        self.log?("receiver report failed: \(error)")
                    }
                }
            }
        })
    }

    private func reportSent() { counts.reportsSent += 1 }

    public func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        socket.close()
    }
}

/// A running screen stream: the display service connection, the UDP socket and its receiver.
public final class ScreenStream {
    public let display: DisplayService
    public let receiver: MediaStreamReceiver
    public let started: DisplayService.Started
    public let offerSource: String

    init(display: DisplayService, receiver: MediaStreamReceiver, started: DisplayService.Started, offerSource: String) {
        self.display = display
        self.receiver = receiver
        self.started = started
        self.offerSource = offerSource
    }

    /// Starts a video stream of display `displayID` toward a socket from `bind`.
    public static func start(session: RSDSession, deviceAddress: String, dial: DeviceDialer, bind: DatagramBinder,
                             displayID: Int64 = 1, log: ((String) -> Void)? = nil) async throws -> ScreenStream {
        let connection = try await DeviceService.connect(named: DisplayService.serviceName, in: session.info, dial: dial, log: log)
        let display = DisplayService(connection: connection)
        let socket = try await bind()
        let receiver = MediaStreamReceiver(socket: socket)
        if let log { await receiver.setLog(log) }
        await receiver.start()
        let (offer, source) = MediaStreamOffer.video()
        do {
            let started = try await display.startVideo(offer: offer, receiverIP: socket.localAddress, receiverPort: socket.localPort,
                                                       senderIP: deviceAddress, displayID: displayID)
            await receiver.configure(started)
            return ScreenStream(display: display, receiver: receiver, started: started, offerSource: source)
        } catch {
            await receiver.stop()
            await connection.close()
            throw error
        }
    }

    /// Waits until RTP has arrived, or the timeout passes. Returns whether it did.
    public func waitForPackets(timeout: Double = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await receiver.counts.rtpPackets > 0 { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    public func stop() async {
        _ = try? await display.stopAll()
        await receiver.stop()
        await display.connection.close()
    }
}
