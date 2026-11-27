import Foundation
import Testing
@testable import Link

/// A datagram socket that records what is sent and hands out queued datagrams.
final class FakeDatagramSocket: DatagramSocket, @unchecked Sendable {
    let localAddress = "fd00::1"
    let localPort: UInt16 = 50_000
    let incoming = AsyncQueue<(data: Data, fromPort: UInt16)>()
    private let lock = NSLock()
    private var sentDatagrams: [(Data, UInt16)] = []
    private(set) var closed = false

    var sent: [(Data, UInt16)] { lock.withLock { sentDatagrams } }

    func send(_ data: Data, toPort port: UInt16) async throws {
        lock.withLock { sentDatagrams.append((data, port)) }
    }

    func receive() async throws -> (data: Data, fromPort: UInt16) {
        try await incoming.next()
    }

    func close() {
        closed = true
        incoming.finish(StreamError.closed)
    }
}

func rtpPacket(sequence: UInt16, marker: Bool = false, ssrc: UInt32 = 0xA1B2_C3D4, payload: Int = 100) -> Data {
    var d = Data([0x80, (marker ? 0x80 : 0) | 100])
    d.appendBigEndian(sequence)
    d.appendBigEndian(UInt32(90_000))
    d.appendBigEndian(ssrc)
    d.append(Data(repeating: 0xEE, count: payload))
    return d
}

func eventually(_ timeout: Double = 3, _ condition: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await condition()
}

@Suite struct MediaStreamWire {
    @Test func recordedOfferParses() throws {
        let fields = try #require(MediaStreamOffer.fields(MediaStreamOffer.recordedVideo))
        #expect(fields["avcMediaStreamNegotiatorMode"] as? Int == MediaStreamOffer.videoMode)
        #expect(fields["avcMediaStreamNegotiatorMediaBlob"] is Data)
        #expect(fields["avcMediaStreamOptionCallID"] != nil)
    }

    @Test func callIDIsReplaced() throws {
        let id = UUID()
        let offer = try MediaStreamOffer.withCallID(MediaStreamOffer.recordedVideo, id)
        let fields = try #require(MediaStreamOffer.fields(offer))
        #expect(fields["avcMediaStreamOptionCallID"] as? String == id.uuidString)
        let original = try #require(MediaStreamOffer.fields(MediaStreamOffer.recordedVideo))
        #expect(fields["avcMediaStreamNegotiatorMediaBlob"] as? Data == original["avcMediaStreamNegotiatorMediaBlob"] as? Data)
        #expect(throws: MediaStreamError.self) { try MediaStreamOffer.withCallID(Data("not a plist".utf8)) }
    }

    @Test func videoOfferAlwaysComes() {
        let (offer, source) = MediaStreamOffer.video()
        #expect(["AVConference", "recorded"].contains(source))
        #expect(MediaStreamOffer.fields(offer)?["avcMediaStreamNegotiatorMode"] as? Int == MediaStreamOffer.videoMode)
    }

    @Test func startInput() {
        let session = UUID()
        let input = DisplayService.videoStartInput(offer: Data([1, 2, 3]), receiverIP: "fd00::1", receiverPort: 50_000,
                                                   senderIP: "fd00::2", displayID: 1, sessionID: session)
        #expect(input.keys.sorted() == ["clientSupportedFeatures", "direction", "negotiatorOffer", "options",
                                        "receiverIP", "receiverPort", "senderIP", "timeout", "type"])
        #expect(input["clientSupportedFeatures"] == .uint64(140))
        #expect(input["direction"]?.string == "output")
        #expect(input["type"]?.string == "video")
        #expect(input["negotiatorOffer"] == .data(Data([1, 2, 3])))
        #expect(input["receiverPort"] == .uint64(50_000))
        #expect(input["receiverIP"]?.string == "fd00::1" && input["senderIP"]?.string == "fd00::2")
        let options = input["options"]
        #expect(options?["VideoStreamForDisplayID"]?["int"] == .int64(1))
        #expect(options?["CoreDeviceVideoDisplayMode"]?["string"]?.string == "DisplayByID")
        #expect(options?["avcMediaStreamOptionClientSessionID"]?["uuid"] == .uuid(session))
        #expect(options?["AVCMediaStreamNegotiatorTransportProtocolType"]?["int"] == .int64(2))
    }

    static let startReply: XPCObject = [
        "negotiatorAnswer": .data(Data([9, 9])),
        "sender": ["port": ["uint": .uint64(61_234)]],
        "streamConfig": [
            "video": [
                "SourcePort": ["int": .int64(61_235)],
                "LocalSSRC": .int64(0xA1B2_C3D4),
                "RemoteSSRC": ["uint": .uint64(0x0102_0304)],
            ],
        ],
    ]

    @Test func startReplyParses() {
        let started = DisplayService.started(from: Self.startReply)
        #expect(started.rtcpPort == 61_235)
        #expect(started.senderPort == 61_234)
        #expect(started.deviceSSRC == 0xA1B2_C3D4)
        #expect(started.hostSSRC == 0x0102_0304)
        #expect(started.answer == Data([9, 9]))
        let empty = DisplayService.started(from: [:])
        #expect(empty.rtcpPort == nil && empty.deviceSSRC == nil && empty.answer == nil)
    }

    @Test func rtpHeader() throws {
        let header = try #require(RTPHeader.parse(rtpPacket(sequence: 0x1234, marker: true)))
        #expect(header == RTPHeader(payloadType: 100, marker: true, sequence: 0x1234, timestamp: 90_000, ssrc: 0xA1B2_C3D4))
        #expect(RTPHeader.parse(Data([0x40] + [UInt8](repeating: 0, count: 11))) == nil)
        #expect(RTPHeader.parse(Data([0x80, 100])) == nil)
        #expect(!RTPHeader.isRTCP(rtpPacket(sequence: 1)))
        #expect(RTPHeader.isRTCP(Data([0x81, 200, 0, 6])))
        #expect(RTPHeader.isRTCP(Data([0x81, 201, 0, 7])))
    }

    @Test func receiverReportBytes() {
        let report = RTCP.receiverReport(hostSSRC: 0x0102_0304, deviceSSRC: 0xA1B2_C3D4, extendedHighestSequence: 0x0001_0005)
        #expect(report == hex("""
            81c90007 01020304 a1b2c3d4 00000000 00010005 00000000 00000000 00000000 \
            81ca0002 01020304 01000000
            """.replacingOccurrences(of: " ", with: "")))
        #expect(report.count == 44)
    }
}

@Suite struct MediaStreamReceiving {
    static let started = DisplayService.Started(rtcpPort: 61_235, senderPort: 61_234, deviceSSRC: nil, hostSSRC: 0x0102_0304, answer: nil, raw: [:])

    @Test func countsAndSequenceWrap() async {
        let receiver = MediaStreamReceiver(socket: FakeDatagramSocket())
        await receiver.configure(Self.started)
        #expect(await receiver.nextReport() == nil)
        await receiver.take(rtpPacket(sequence: 0xFFFE))
        await receiver.take(rtpPacket(sequence: 0xFFFF, marker: true))
        await receiver.take(rtpPacket(sequence: 0x0000))
        await receiver.take(rtpPacket(sequence: 0xFFFD))
        await receiver.take(rtpPacket(sequence: 0x0002, marker: true))
        await receiver.take(Data([0x81, 200, 0, 6] + [UInt8](repeating: 0, count: 24)))
        await receiver.take(Data([1, 2, 3]))
        let counts = await receiver.counts
        #expect(counts.rtpPackets == 5)
        #expect(counts.rtpBytes == 5 * 112)
        #expect(counts.frames == 2)
        #expect(counts.rtcpPackets == 1)
        #expect(counts.deviceSSRC == 0xA1B2_C3D4)
        #expect(counts.extendedHighestSequence == 0x0001_0002)
        let (report, port) = try! #require(await receiver.nextReport())
        #expect(port == 61_235)
        #expect(report == RTCP.receiverReport(hostSSRC: 0x0102_0304, deviceSSRC: 0xA1B2_C3D4, extendedHighestSequence: 0x0001_0002))
    }

    @Test func runningReceiverReportsToTheRTCPPort() async throws {
        let socket = FakeDatagramSocket()
        let receiver = MediaStreamReceiver(socket: socket)
        await receiver.configure(Self.started)
        await receiver.start(reportInterval: 0.05)
        for n in 0..<10 { socket.incoming.push((rtpPacket(sequence: UInt16(n), marker: n % 5 == 4), 61_234)) }
        #expect(await eventually { await receiver.counts.rtpPackets == 10 && socket.sent.count >= 2 })
        #expect(await receiver.counts.frames == 2)
        #expect(socket.sent.allSatisfy { $0.1 == 61_235 && $0.0.count == 44 && $0.0[1] == 201 })
        #expect(await receiver.counts.reportsSent >= 2)
        await receiver.stop()
        #expect(socket.closed)
    }

    @Test func startVideoOverRemoteXPC() async throws {
        let (client, server) = PipeEnd.pair()
        let device = FakeDevice(server)
        let connection = RemoteXPCConnection(stream: client)
        async let connected: Void = connection.connect()
        try await device.accept()
        _ = try await device.messages(3)
        try await connected

        let display = DisplayService(connection: connection)
        let start = Task { try await display.startVideo(offer: MediaStreamOffer.recordedVideo, receiverIP: "fd00::1", receiverPort: 50_000, senderIP: "fd00::2") }
        let request = try #require(try await device.messages(1).first?.1.body)
        #expect(request["CoreDevice.featureIdentifier"]?.string == DisplayService.startFeature)
        #expect(request["CoreDevice.actionIdentifier"]?.string == DisplayService.startAction)
        #expect(request["CoreDevice.input"]?["negotiatorOffer"] == .data(MediaStreamOffer.recordedVideo))
        #expect(request["CoreDevice.input"]?["receiverPort"] == .uint64(50_000))
        try await device.send(XPCMessage(flags: [.alwaysSet, .dataPresent], messageID: 1,
                                         body: ["CoreDevice.output": MediaStreamWire.startReply]), on: 3)
        let started = try await start.value
        #expect(started.rtcpPort == 61_235 && started.hostSSRC == 0x0102_0304)
        await connection.close()
    }
}

@Suite struct DatagramSockets {
    @Test func kernelSocketLoopback() async throws {
        let a = try KernelDatagramSocket.bind(localAddress: "::1", remoteHost: "::1")
        let b = try KernelDatagramSocket.bind(localAddress: "::1", remoteHost: "::1")
        defer { a.close(); b.close() }
        #expect(a.localPort != 0 && b.localPort != 0 && a.localPort != b.localPort)

        try await a.send(Data("rtp".utf8), toPort: b.localPort)
        let first = try await withTimeout(5, "datagram at b") { try await b.receive() }
        #expect(first.data == Data("rtp".utf8))
        #expect(first.fromPort == a.localPort)
        try await b.send(Data("rtcp".utf8), toPort: first.fromPort)
        let back = try await withTimeout(5, "datagram at a") { try await a.receive() }
        #expect(back.data == Data("rtcp".utf8))
        #expect(back.fromPort == b.localPort)

        let c = try KernelDatagramSocket.bind(localAddress: "::1", remoteHost: "::1")
        defer { c.close() }
        try await c.send(Data("third port".utf8), toPort: a.localPort)
        let third = try await withTimeout(5, "datagram from a third port") { try await a.receive() }
        #expect(third.fromPort == c.localPort)
    }

    @Test func kernelSocketKeepsOnlyTheRemoteHost() async throws {
        let a = try KernelDatagramSocket.bind(localAddress: "::1", remoteHost: "fd00::99")
        defer { a.close() }
        let b = try KernelDatagramSocket.bind(localAddress: "::1", remoteHost: "::1")
        defer { b.close() }
        try await b.send(Data("stray".utf8), toPort: a.localPort)
        let got = Task { try await a.receive() }
        try await Task.sleep(nanoseconds: 300_000_000)
        a.close()
        await #expect(throws: StreamError.self) { _ = try await got.value }
    }

    @Test func sameNetworkAddress() {
        let candidates = ["fe80::1%utun4", "fdb2:8b62:da9f::2", "fd3c:1f78:7e54::2", "2001:db8::5"]
        #expect(InterfaceAddresses.local(sameNetworkAs: "fdb2:8b62:da9f::1", candidates: candidates) == "fdb2:8b62:da9f::2")
        #expect(InterfaceAddresses.local(sameNetworkAs: "fdb2:8b62:da9f::2", candidates: candidates) == nil)
        #expect(InterfaceAddresses.local(sameNetworkAs: "fd00:aaaa::1", candidates: candidates) == nil)
        #expect(InterfaceAddresses.local(sameNetworkAs: "not an address", candidates: candidates) == nil)
    }

    final class Box: @unchecked Sendable { var stack: NetStack? }

    @Test func tunnelSocketTalksToTheDeviceOnly() async throws {
        let toHost = Box()
        let toDevice = Box()
        let other = Box()
        let hostAddress = IPv6Address("fd00::1")!
        let deviceAddress = IPv6Address("fd00::2")!
        let host = NetStack(address: hostAddress, mtu: 1500) { packet in toDevice.stack?.deliver(packet) }
        let device = NetStack(address: deviceAddress, mtu: 1500) { packet in toHost.stack?.deliver(packet) }
        let stranger = NetStack(address: IPv6Address("fd00::3")!, mtu: 1500) { packet in toHost.stack?.deliver(packet) }
        toHost.stack = host
        toDevice.stack = device
        other.stack = stranger
        defer { host.stop(); device.stop(); stranger.stop() }

        let socket = try TunnelDatagramSocket.bind(on: host, device: deviceAddress)
        let datagram: DatagramSocket = socket
        #expect(datagram.localAddress == hostAddress.description)
        #expect(datagram.localPort != 0)

        let rtcp = try device.bindUDP(localPort: 61_235)
        let sender = try device.connectUDP(to: hostAddress, port: datagram.localPort, localPort: 61_234)
        let intruder = try stranger.connectUDP(to: hostAddress, port: datagram.localPort, localPort: 61_234)

        try await intruder.send(Data("not from the device".utf8))
        try await sender.send(rtpPacket(sequence: 7))
        let got = try await withTimeout(5, "RTP at the host") { try await datagram.receive() }
        #expect(got.data == rtpPacket(sequence: 7))
        #expect(got.fromPort == 61_234)

        try await datagram.send(Data("report".utf8), toPort: 61_235)
        let (report, from, port) = try await withTimeout(5, "RTCP at the device") { try await rtcp.receiveFrom() }
        #expect(report == Data("report".utf8))
        #expect(from == hostAddress && port == datagram.localPort)

        let receiver = MediaStreamReceiver(socket: socket)
        await receiver.configure(MediaStreamReceiving.started)
        await receiver.start(reportInterval: 0.05)
        try await sender.send(rtpPacket(sequence: 8, marker: true))
        let (pushed, _, _) = try await withTimeout(5, "a receiver report at the device") { try await rtcp.receiveFrom() }
        #expect(pushed.count == 44 && pushed[1] == 201)
        #expect(await receiver.counts.frames == 1)
        await receiver.stop()
    }
}

@Suite struct ScreenCapture {
    @Test func input() {
        #expect(ScreenCaptureService.input() == ["requestedFormat": "png"])
        #expect(ScreenCaptureService.input(displayUniqueID: "D1", format: "jpeg") == ["requestedFormat": "jpeg", "displayUniqueID": "D1"])
    }

    @Test func screenshotFromOutput() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let shot = try ScreenCaptureService.screenshot(from: ["image": .data(png), "imageFormat": "png", "displayUniqueID": "D1"])
        #expect(shot.image == png && shot.format == "png" && shot.displayUniqueID == "D1")
        #expect(throws: MediaStreamError.self) { try ScreenCaptureService.screenshot(from: ["imageFormat": "png"]) }
        #expect(throws: MediaStreamError.self) { try ScreenCaptureService.screenshot(from: ["image": .fileTransfer(id: 4, [:])]) }
    }

    @Test func captureOverRemoteXPC() async throws {
        let (client, server) = PipeEnd.pair()
        let device = FakeDevice(server)
        let connection = RemoteXPCConnection(stream: client)
        async let connected: Void = connection.connect()
        try await device.accept()
        _ = try await device.messages(3)
        try await connected

        let capture = Task { try await ScreenCaptureService(connection: connection).capture() }
        let request = try #require(try await device.messages(1).first?.1.body)
        #expect(request["CoreDevice.featureIdentifier"]?.string == ScreenCaptureService.feature)
        #expect(request["CoreDevice.actionIdentifier"]?.string == ScreenCaptureService.action)
        #expect(request["CoreDevice.input"]?["requestedFormat"]?.string == "png")
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try await device.send(XPCMessage(flags: [.alwaysSet, .dataPresent], messageID: 1,
                                         body: ["CoreDevice.output": ["image": .data(png), "imageFormat": "png"]]), on: 3)
        #expect(try await capture.value.image == png)
        await connection.close()
    }

    @Test func actionKey() {
        #expect(CoreDeviceRequest(feature: "f").dictionary["CoreDevice.actionIdentifier"] == nil)
        #expect(CoreDeviceRequest(feature: "f", action: "a").dictionary["CoreDevice.actionIdentifier"]?.string == "a")
    }
}

/// A stand-in for an archived string class the host doesn't have.
@objc(LinkTestForeignString)
final class ForeignString: NSObject, NSCoding {
    let value: String
    init(_ value: String) { self.value = value }
    func encode(with coder: NSCoder) { coder.encode(value, forKey: "NS.string") }
    required init?(coder: NSCoder) { value = coder.decodeObject(forKey: "NS.string") as? String ?? "" }
}

@Suite struct AccessibilityTranslator {
    static func rectValue(_ r: CGRect) -> NSValue {
        #if os(macOS)
        return NSValue(rect: r)
        #else
        var v = r
        return NSValue(bytes: &v, objCType: "{CGRect={CGPoint=dd}{CGSize=dd}}")
        #endif
    }

    static func classNames(in archive: Data) -> [String] {
        let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any]
        let objects = plist?["$objects"] as? [Any] ?? []
        return objects.compactMap { ($0 as? [String: Any])?["$classname"] as? String }
    }

    @Test func requestArchivesUnderApplesNames() throws {
        let element = AXPTranslation(pid: 321, objectID: 77, isApplicationElement: true)
        let request = AXTranslatorClient.attributesRequest([.label, .frame], of: element)
        let archive = AXPCoding.archive(request)
        let names = Self.classNames(in: archive)
        #expect(names.contains("AXPTranslatorRequest"))
        #expect(names.contains("AXPTranslationObject"))
        #expect(!names.contains { $0.hasPrefix("Link") })

        let decoded = try #require(AXPCoding.unarchive(archive) as? AXPRequest)
        #expect(decoded.requestType == 5)
        #expect((decoded.parameters?["attributes"] as? [NSNumber])?.map(\.intValue) == [3, 21])
        #expect(decoded.translation?.pid == 321)
        #expect(decoded.translation?.objectID?.uint64Value == 77)
        #expect(decoded.translation?.isApplicationElement == true)
    }

    @Test func requestParameters() throws {
        let hit = AXPRequest(requestType: AXTranslatorClient.RequestType.hitTest.rawValue,
                             parameters: ["point": AXPCoding.point(CGPoint(x: 10, y: 20)), "displayId": NSNumber(value: 0)])
        let decoded = try #require(AXPCoding.unarchive(AXPCoding.archive(hit)) as? AXPRequest)
        #expect(decoded.requestType == 6)
        let point = try #require(decoded.parameters?["point"] as? NSValue)
        #expect(String(cString: point.objCType).contains("Point"))
    }

    static func attributesResponse() -> AXPResponse {
        let child1 = AXPTranslation(pid: 321, objectID: 1001)
        let child2 = AXPTranslation(pid: 321, objectID: 1002)
        let values: NSDictionary = [
            NSNumber(value: 3): "General",
            NSNumber(value: 21): rectValue(CGRect(x: 16, y: 120, width: 361, height: 44)),
            NSNumber(value: 45): NSNumber(value: 9),
            NSNumber(value: 53): ForeignString("On"),
            NSNumber(value: 8): [child1, child2] as NSArray,
        ]
        return AXPResponse(associatedRequestType: 5, resultData: values, associatedTranslationObject: AXPTranslation(pid: 321, objectID: 1000))
    }

    static func deviceArchive(_ response: AXPResponse) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.outputFormat = .binary
        archiver.setClassName("AXPTranslatorResponse", for: AXPResponse.self)
        archiver.setClassName("AXPTranslationObject", for: AXPTranslation.self)
        archiver.setClassName("AXForeignAttributedString", for: ForeignString.self)
        archiver.encode(response, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    @Test func attributeResponseDecodes() throws {
        let archive = Self.deviceArchive(Self.attributesResponse())
        let response = try #require(AXPCoding.unarchive(archive) as? AXPResponse)
        #expect(response.associatedRequestType == 5)
        let values = AXTranslatorClient.values(in: response)
        #expect(Set(values.keys) == [3, 8, 21, 45, 53])
        let root = AXPTranslation(pid: 321, objectID: 1000)
        let (element, children) = AXTranslatorClient.element(root, depth: 2, values: values)
        #expect(element.label == "General")
        #expect(element.value == "On")
        #expect(element.role == 9)
        #expect(element.frame == CGRect(x: 16, y: 120, width: 361, height: 44))
        #expect(element.childCount == 2 && element.depth == 2)
        #expect(children.map { $0.objectID?.uint64Value } == [1001, 1002])
        #expect(children.map(\.pid) == [321, 321])
    }

    @Test func rectOnlyFromRectValues() {
        #expect(AXPCoding.rect(Self.rectValue(CGRect(x: 1, y: 2, width: 3, height: 4))) == CGRect(x: 1, y: 2, width: 3, height: 4))
        #expect(AXPCoding.rect(AXPCoding.point(CGPoint(x: 1, y: 2))) == nil)
        #expect(AXPCoding.rect("frame") == nil)
    }

    @Test func applicationAnswer() throws {
        let app = AXPTranslation(pid: 55, objectID: 0, isApplicationElement: true)
        let archive = Self.deviceArchive(AXPResponse(associatedRequestType: 4, resultData: app))
        let response = try #require(AXPCoding.unarchive(archive) as? AXPResponse)
        let found = try #require(AXTranslatorClient.translation(in: response))
        #expect(found.pid == 55 && found.isApplicationElement)
    }

    @Test func requestAndAnswerOverDTX() async throws {
        let (clientEnd, deviceEnd) = PipeEnd.pair()
        let connection = DTXConnection(stream: clientEnd)
        try await connection.start()
        let client = AXTranslatorClient(connection: connection)
        client.timeout = 3

        var reader = DTXFragmentReader()
        func nextFromClient() async throws -> DTXMessage {
            while true {
                if let m = try reader.next() { return m }
                reader.append(try await deviceEnd.readSome(max: 65536))
            }
        }
        _ = try await nextFromClient()

        let element = AXPTranslation(pid: 321, objectID: 1000)
        let ask = Task { try await client.send(AXTranslatorClient.attributesRequest([.label, .frame, .children, .role, .value], of: element)) }
        let call = try await nextFromClient()
        #expect(call.selector == "processDataFromHost:")
        let carried = try #require(call.arguments.first?.object as? Data)
        let request = try #require(AXPCoding.unarchive(carried) as? AXPRequest)
        #expect(request.requestType == 5 && request.translation?.objectID?.uint64Value == 1000)
        try await deviceEnd.write(DTXMessage.ok(replyingTo: call).encoded())

        let bulk = Self.deviceArchive(AXPResponse(associatedRequestType: 11, resultData: NSArray()))
        try await deviceEnd.write(DTXMessage.call("processDataFromRemoteDevice:", [.object(bulk as NSData)], identifier: 1, channel: 0, expectsReply: false).encoded())
        let answer = Self.deviceArchive(Self.attributesResponse())
        try await deviceEnd.write(DTXMessage.call("processDataFromRemoteDevice:", [.object(answer as NSData)], identifier: 2, channel: 0, expectsReply: false).encoded())

        let response = try await ask.value
        #expect(response.associatedRequestType == 5)
        #expect(AXTranslatorClient.text(AXTranslatorClient.values(in: response)[3]) == "General")
        await connection.close()
    }
}
