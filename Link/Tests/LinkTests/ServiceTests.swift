import Foundation
import Testing
@testable import Link

@Suite struct CoreDeviceEnvelope {
    @Test func requestKeys() {
        let request = CoreDeviceRequest(feature: AppService.listApps, input: ["includeAppClips": true],
                                        deviceIdentifier: "D", invocationIdentifier: "I")
        let d = request.dictionary
        #expect(d.keys.sorted() == [
            "CoreDevice.CoreDeviceDDIProtocolVersion", "CoreDevice.action", "CoreDevice.coreDeviceVersion",
            "CoreDevice.deviceIdentifier", "CoreDevice.featureIdentifier", "CoreDevice.input", "CoreDevice.invocationIdentifier",
        ])
        #expect(d["CoreDevice.featureIdentifier"]?.string == "com.apple.coredevice.feature.listapps")
        #expect(d["CoreDevice.CoreDeviceDDIProtocolVersion"] == .int64(2))
        #expect(d["CoreDevice.action"] == .dictionary(XPCDict()))
        #expect(d["CoreDevice.input"]?["includeAppClips"]?.bool == true)
    }

    @Test func version() {
        let v = CoreDeviceRequest.versionDictionary("642.15")
        #expect(v["components"] == .array([.uint64(642), .uint64(15)]))
        #expect(v["originalComponentsCount"] == .int64(2))
        #expect(v["stringValue"]?.string == "642.15")
    }

    @Test func streamingWrapsInput() {
        let side = UUID()
        let d = CoreDeviceRequest(feature: AppService.streamAppList, input: ["a": true]).streamingDictionary(sideChannel: side)
        #expect(d["CoreDevice.input"]?["actualInput"]?["a"]?.bool == true)
        #expect(d["CoreDevice.input"]?["streamProxy"]?["sideChannel"] == .uuid(side))
    }

    @Test func outputAndError() throws {
        let ok: XPCDict = ["CoreDevice.output": ["apps": .array([])]]
        #expect(try CoreDeviceRequest.output(of: ok, feature: "f")["apps"] == .array([]))
        let failed: XPCDict = ["CoreDevice.error": ["code": .int64(1001), "userInfo": ["NSLocalizedDescription": "nope"]]]
        #expect {
            try CoreDeviceRequest.output(of: failed, feature: "f")
        } throws: { error in
            guard case CoreDeviceError.failed(_, let code, let text) = error else { return false }
            return code == 1001 && text == "nope"
        }
        #expect(throws: CoreDeviceError.self) { try CoreDeviceRequest.output(of: ["other": true], feature: "f") }
    }

    @Test func launchInput() {
        let d = AppService.launchInput(bundleIdentifier: "com.apple.mobilesafari")
        #expect(d["applicationSpecifier"]?["bundleIdentifier"]?["_0"]?.string == "com.apple.mobilesafari")
        #expect(d["options"]?["user"]?["shortName"]?.string == "mobile")
        #expect(d["options"]?["terminateExisting"]?.bool == false)
        #expect(d["options"]?["platformSpecificOptions"]?.data?.isEmpty == false)
    }

    @Test func appFromReply() {
        let app = AppService.app(from: ["bundleIdentifier": "com.example.a", "name": "A", "version": "1.0", "isRemovable": true])
        #expect(app?.bundleIdentifier == "com.example.a")
        #expect(app?.name == "A")
        #expect(AppService.app(from: ["name": "no id"]) == nil)
    }
}

@Suite struct HIDReports {
    @Test func digitizerTouchDownAtCentre() {
        let report = HIDReport.digitizer([.init(touching: true, x: 0.5, y: 0.5)])
        #expect(report.count == 58)
        #expect(report.prefix(8) == hex("09 01 05 c2 0080 0080"))
        #expect(report[40] == 2)
        #expect(report[8..<40].allSatisfy { $0 == 0 })
        #expect(report[41...].allSatisfy { $0 == 0 })
    }

    @Test func digitizerLiftAndCorners() {
        let lift = HIDReport.digitizer([.init(touching: false, x: 1, y: 0)])
        #expect(lift.prefix(8) == hex("09 01 05 02 ffff 0000"))
        let clamped = HIDReport.digitizer([.init(touching: true, x: -3, y: 7)])
        #expect(clamped.prefix(8) == hex("09 01 05 c2 0000 ffff"))
    }

    @Test func digitizerTwoContacts() {
        let report = HIDReport.digitizer([.init(identity: 1, touching: true, x: 0, y: 0), .init(identity: 2, touching: true, x: 1, y: 1)])
        #expect(report[1] == 2)
        #expect(report[3] == 0xc1)
        #expect(report[8] == 0xc2)
        #expect(report[9...12] == hex("ffffffff")[...])
        #expect(report[40] == 1 && report[41] == 2)
    }

    @Test func keyboardBitmap() {
        let a = HIDReport.keyboard(pressed: [0x04])
        #expect(a.count == 39)
        #expect(a[0] == 0x01 && a[1] == 0x10)
        let gui = HIDReport.keyboard(pressed: [KeyboardLayout.leftGUI])
        #expect(gui[29] == 0x08)
        let shiftA = HIDReport.keyboard(pressed: [KeyboardLayout.leftShift, 0x04])
        #expect(shiftA[1] == 0x10 && shiftA[29] == 0x02)
        #expect(HIDReport.keyboard(pressed: []).dropFirst().allSatisfy { $0 == 0 })
    }

    @Test func usLayout() {
        #expect(KeyboardLayout.stroke(for: "a") == .init(usage: 0x04, shift: false))
        #expect(KeyboardLayout.stroke(for: "Z") == .init(usage: 0x1d, shift: true))
        #expect(KeyboardLayout.stroke(for: "0") == .init(usage: 0x27, shift: false))
        #expect(KeyboardLayout.stroke(for: "!") == .init(usage: 0x1e, shift: true))
        #expect(KeyboardLayout.stroke(for: "?") == .init(usage: 0x38, shift: true))
        #expect(KeyboardLayout.stroke(for: " ") == .init(usage: 0x2c, shift: false))
        #expect(KeyboardLayout.stroke(for: "\n") == .init(usage: 0x28, shift: false))
        #expect(KeyboardLayout.stroke(for: "é") == nil)
    }

    @Test func typingReports() {
        let (reports, untypeable) = KeyboardLayout.reports(for: "aB")
        #expect(untypeable.isEmpty)
        #expect(reports == [
            HIDReport.keyboard(pressed: [0x04]),
            HIDReport.keyboard(pressed: []),
            HIDReport.keyboard(pressed: [KeyboardLayout.leftShift]),
            HIDReport.keyboard(pressed: [KeyboardLayout.leftShift, 0x05]),
            HIDReport.keyboard(pressed: []),
        ])
        #expect(KeyboardLayout.reports(for: "a☃").untypeable == ["☃"])
    }

    @Test func universalHIDMessages() throws {
        let report = HIDReport.digitizer([.init(touching: true, x: 0.25, y: 0.75)])
        let message = UniversalHIDService.sendMessage(report: report, serviceID: 0x101)
        let decoded = try XPCCoding.decode(XPCCoding.encode(.dictionary(message)))
        #expect(decoded["messageType"]?.string == "Request")
        #expect(decoded["featureIdentifier"]?.string == "com.apple.coredevice.feature.remote.universalhidservice")
        #expect(decoded["payload"]?["send"]?["_0"]?.data == report)
        #expect(decoded["payload"]?["send"]?["_1"] == .uint64(0x101))
        #expect(UniversalHIDService.connectedServicesMessage["payload"]?["connectedServices"] == .dictionary(XPCDict()))
        #expect(UniversalHIDService.resetGestureMessage(serviceID: 0x501)["payload"]?["resetGestureState"]?["_0"] == .uint64(0x501))
    }

    @Test func connectedServiceDescriptors() {
        let reply: XPCDict = ["connectedServices": [
            ["_ServiceID": .uint64(0x101), "Product": "CoreDevice touchscreen(nil)", "PrimaryUsagePage": .int64(0x0d), "PrimaryUsage": .int64(4)],
            ["_ServiceID": .uint64(0x200), "Product": "keyboard", "PrimaryUsagePage": .uint64(1), "PrimaryUsage": .uint64(6)],
            ["Product": "no id"],
        ]]
        let list = UniversalHIDService.descriptors(from: reply)
        #expect(list.map(\.serviceID) == [0x101, 0x200])
        #expect(list[0].isTouchscreen && !list[0].isKeyboard)
        #expect(list[1].isKeyboard)
    }

    @Test func indigoMessages() {
        let home = IndigoHIDService.buttonMessage(.home, state: 1)
        #expect(home["messageType"]?.string == "IndigoButtonEvent")
        #expect(home["featureIdentifier"]?.string == "com.apple.coredevice.feature.remote.hid.button")
        #expect(home["payload"]?["usagePage"] == .uint64(0x0c))
        #expect(home["payload"]?["usageCode"] == .uint64(0x40))
        #expect(home["payload"]?["state"] == .uint64(1))
        let touch = IndigoHIDService.digitizerMessage(x: 0.1, y: 0.2, phase: .up)
        #expect(touch["payload"]?["pointOne"]?["x"] == .double(0.1))
        #expect(touch["payload"]?["eventType"] == .int64(2))
    }
}

@Suite struct DTXWire {
    @Test func auxiliaryEncoding() {
        let aux = DTXMessage.encodeArguments([.int32(7), .int64(9)])
        #expect(aux == hex("f001000000000000 1c00000000000000 0a000000 03000000 07000000 0a000000 06000000 0900000000000000"))
        #expect(DTXMessage.encodeArguments([]) == Data())
    }

    @Test func headerLayout() {
        let message = DTXMessage(kind: .ok, identifier: 5, conversationIndex: 1, channel: -2, expectsReply: false)
        #expect(message.encoded() == hex("795b3d1f 20000000 0000 0100 10000000 05000000 01000000 feffffff 00000000 00000000 00000000 00000000 00000000"))
    }

    @Test func callRoundTrip() throws {
        let call = DTXMessage.call("deviceInspectorMoveWithOptions:", [.object(AXAuditService.moveOptions(.next)), .int32(3), .null],
                                   identifier: 12, channel: 0, expectsReply: true)
        let bytes = call.encoded()
        #expect(bytes[28] == 1)
        #expect(bytes[32] == 2 && bytes[33] == 0x10)
        var reader = DTXFragmentReader()
        reader.append(bytes.prefix(40))
        #expect(try reader.next() == nil)
        reader.append(bytes.dropFirst(40))
        let decoded = try #require(try reader.next())
        #expect(decoded.selector == "deviceInspectorMoveWithOptions:")
        #expect(decoded.identifier == 12 && decoded.expectsReply)
        #expect(decoded.arguments.count == 3)
        #expect(decoded.arguments[1] == .int32(3))
        #expect(decoded.arguments[2] == .null)
        let options = decoded.arguments[0].object as? [String: Any]
        #expect(options?["ObjectType"] as? String == "passthrough")
        #expect((options?["Value"] as? [String: Any])?["direction"] as? Int == 4)
    }

    @Test func fragmentedMessage() throws {
        let whole = DTXMessage(kind: .object, identifier: 3, conversationIndex: 1, channel: 0, expectsReply: false,
                               payload: DTXArchive.archive(["k": "v"] as NSDictionary))
        let body = whole.encoded().dropFirst(32)
        let split = body.count / 2
        func header(index: UInt16, count: UInt16, length: Int) -> Data {
            var h = Data()
            h.appendLittleEndian(DTXMessage.magic)
            h.appendLittleEndian(UInt32(32))
            h.appendLittleEndian(index)
            h.appendLittleEndian(count)
            h.appendLittleEndian(UInt32(length))
            h.appendLittleEndian(UInt32(3))
            h.appendLittleEndian(UInt32(1))
            h.appendLittleEndian(Int32(0))
            h.appendLittleEndian(UInt32(0))
            return h
        }
        var reader = DTXFragmentReader()
        reader.append(header(index: 0, count: 3, length: body.count))
        reader.append(header(index: 1, count: 3, length: split) + body.prefix(split))
        #expect(try reader.next() == nil)
        reader.append(header(index: 2, count: 3, length: body.count - split) + body.dropFirst(split))
        let message = try #require(try reader.next())
        #expect((message.object as? [String: String])?["k"] == "v")
        #expect(message.conversationIndex == 1)
    }

    @Test func okReply() {
        let incoming = DTXMessage.call("hostInspectorCurrentElementChanged:", identifier: 40, channel: 0, expectsReply: true)
        let ok = DTXMessage.ok(replyingTo: incoming)
        #expect(ok.identifier == 40 && ok.conversationIndex == 1 && ok.kind == 0 && !ok.expectsReply)
    }

    @Test func connectionHandshakeAndReply() async throws {
        let (client, device) = PipeEnd.pair()
        let connection = DTXConnection(stream: client)
        try await connection.start()

        var reader = DTXFragmentReader()
        func nextFromClient() async throws -> DTXMessage {
            while true {
                if let m = try reader.next() { return m }
                reader.append(try await device.readSome(max: 65536))
            }
        }
        let hello = try await nextFromClient()
        #expect(hello.selector == "_notifyOfPublishedCapabilities:")
        #expect((hello.arguments.first?.object as? [String: Int])?["com.apple.private.DTXConnection"] == 1)

        let deviceCaps = DTXMessage.call("_notifyOfPublishedCapabilities:", [.object(["com.apple.accessibility.axAudit": 1] as NSDictionary)],
                                         identifier: 1, channel: 0, expectsReply: false)
        try await device.write(deviceCaps.encoded())
        let caps = try await connection.waitForCapabilities(timeout: 2)
        #expect(caps["com.apple.accessibility.axAudit"] as? Int == 1)

        async let reply = connection.call("deviceCapabilities")
        let request = try await nextFromClient()
        #expect(request.selector == "deviceCapabilities")
        let answer = DTXMessage(kind: .object, identifier: request.identifier, conversationIndex: 1, channel: 0, expectsReply: false,
                                payload: DTXArchive.archive(["Inspector"] as NSArray))
        try await device.write(answer.encoded())
        #expect(try await reply?.object as? [String] == ["Inspector"])

        let event = DTXMessage.call("hostInspectorCurrentElementChanged:", [.object(NSArray())], identifier: 2, channel: 0, expectsReply: true)
        try await device.write(event.encoded())
        let ack = try await nextFromClient()
        #expect(ack.kind == 0 && ack.identifier == 2 && ack.conversationIndex == 1)
        _ = try await connection.incoming.next()
        let pushed = try await connection.incoming.next()
        #expect(pushed.selector == "hostInspectorCurrentElementChanged:")

        await connection.answer("hostAPIVersion", with: NSNumber(value: 7))
        try await device.write(DTXMessage.call("hostAPIVersion", identifier: 3, channel: 0, expectsReply: true).encoded())
        let version = try await nextFromClient()
        #expect(version.kind == 3 && version.identifier == 3 && version.conversationIndex == 1)
        #expect(version.object as? Int == 7)
        await connection.close()
    }
}

@Suite struct AccessibilityAudit {
    static func focusEvent(caption: String, element: Data) -> DTXMessage {
        let focus = AXAuditService.wrap("AXAuditInspectorFocus_v1", AXAuditService.wrap("passthrough", [
            "CaptionTextValue_v1": caption,
            "ElementValue_v1": AXAuditService.wrap("AXAuditElement_v1", AXAuditService.wrap("passthrough", [
                "PlatformElementValue_v1": element,
            ] as NSDictionary)),
        ] as NSDictionary))
        return DTXMessage.call("hostInspectorCurrentElementChanged:", [.object([focus] as NSArray)], identifier: 9, channel: 0, expectsReply: false)
    }

    @Test func unwrap() {
        let wrapped = AXAuditService.wrap("AXAuditElement_v1", AXAuditService.wrap("passthrough", ["k": 1] as NSDictionary))
        let value = AXAuditService.unwrap(wrapped) as? [String: Any]
        #expect(value?["ObjectType"] as? String == "AXAuditElement_v1")
        #expect(value?["k"] as? Int == 1)
    }

    @Test func elementFromEvent() throws {
        let event = Self.focusEvent(caption: "Settings, Button", element: Data([1, 2, 3]))
        let decoded = try #require(try { var r = DTXFragmentReader(); r.append(event.encoded()); return try r.next() }())
        let element = try #require(AXAuditService.element(from: decoded))
        #expect(element.caption == "Settings, Button")
        #expect(element.platformElement == Data([1, 2, 3]))
        #expect(element.strings.contains { $0.value == "Settings, Button" })
    }

    @Test func moveOptions() {
        let options = AXAuditService.unwrap(AXAuditService.moveOptions(.first)) as? [String: Any]
        #expect(options?["direction"] as? Int == 5)
        #expect(options?["includeContainers"] as? Int == 1)
        #expect(options?["allowNonAX"] as? Int == 0)
    }
}

@Suite struct LockdownCheckin {
    @Test func checkinExchange() async throws {
        let (client, device) = PipeEnd.pair()
        let task = Task { try await ServiceCheckin.run(on: client) }
        let reader = StreamReader(device)
        let request = try await PlistFraming.read(from: reader)
        #expect(request["Request"] as? String == "RSDCheckin")
        #expect(request["ProtocolVersion"] as? String == "2")
        let trailing = DTXMessage.call("_notifyOfPublishedCapabilities:", identifier: 1, channel: 0, expectsReply: false).encoded()
        try await device.write(try PlistFraming.frame(["Request": "RSDCheckin"]) + PlistFraming.frame(["Request": "StartService"]) + trailing)
        let (stream, replies) = try await task.value
        #expect(replies.count == 2)
        var dtx = DTXFragmentReader()
        while true {
            if let m = try dtx.next() {
                #expect(m.selector == "_notifyOfPublishedCapabilities:")
                break
            }
            dtx.append(try await stream.readSome(max: 65536))
        }
    }

    @Test func refused() async throws {
        let (client, device) = PipeEnd.pair()
        let task = Task { try await ServiceCheckin.run(on: client) }
        _ = try await PlistFraming.read(from: StreamReader(device))
        try await device.write(try PlistFraming.frame(["Request": "RSDCheckin"]) + PlistFraming.frame(["Request": "StartService", "Error": "ServiceProhibited"]))
        await #expect(throws: CheckinError.self) { _ = try await task.value }
    }
}

@Suite struct DisplayInfo {
    @Test func pointSizeFromBounds() {
        let info: XPCObject = ["displays": [
            ["displayId": .int64(1), "bounds": ["origin": ["x": .double(0), "y": .double(0)], "size": ["width": .double(402), "height": .double(874)]], "pointScale": .double(3)],
        ]]
        let size = DeviceInfoService.pointSize(in: info)
        #expect(size?.width == 402 && size?.height == 874)
        #expect(DeviceInfoService.pointSize(in: ["nothing": true]) == nil)
    }

    @Test func commandLinePoints() {
        let fraction = ServiceCommands.point("0.5", "0.25", options: [:])
        #expect(fraction?.0 == 0.5 && fraction?.1 == 0.25)
        let points = ServiceCommands.point("201", "437", options: [:])
        #expect(points?.0 == 0.5 && points?.1 == 0.5)
        let custom = ServiceCommands.point("100", "100", options: ["size": "200x400"])
        #expect(custom?.0 == 0.5 && custom?.1 == 0.25)
    }
}
