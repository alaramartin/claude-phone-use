import Foundation

/// linktool commands for the services RSD lists. The device is named by `--host` and `--rsd`,
/// or by the LINK_HOST and LINK_RSD_PORT environment variables.
public enum ServiceCommands {
    public static func register() {
        #if os(macOS)
        Tool.commands["find-rsd"] = findRSD
        #endif
        Tool.commands["probe"] = probe
        Tool.commands["ports"] = ports
        Tool.commands["apps"] = apps
        Tool.commands["tap"] = tap
        Tool.commands["swipe"] = swipe
        Tool.commands["type"] = type
        Tool.commands["press"] = press
        Tool.commands["hid-services"] = hidServices
        Tool.commands["ax-dump"] = axDump
        Tool.commands["display"] = display
        Tool.commands["stream"] = stream
        Tool.commands["media-info"] = mediaInfo
        Tool.commands["shot"] = shot
        Tool.commands["processes"] = processes
        Tool.commands["ax-tree"] = axTree
        Tool.commands["lockdown"] = lockdown
        Tool.commands["syslog"] = syslog
    }

    /// `syslog <seconds> <process>`: the phone's system log for a while, keeping only lines from
    /// processes whose name contains `process`. Other lines are dropped before they are printed.
    static func syslog(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let rest = target.rest
            guard rest.count >= 2, let seconds = Double(rest[0]) else {
                RSDCommands.usage("linktool syslog <seconds> <process>")
                return
            }
            let process = rest[1]
            let name = "com.apple.syslog_relay.shim.remote"
            guard let service = session.info.service(name) else { throw CoreDeviceError.serviceNotListed(name) }
            let raw = try await target.dial(service.port)
            let (stream, _) = try await ServiceCheckin.run(on: raw)
            let deadline = Date().addingTimeInterval(seconds)
            var pending = Data()
            func emit(_ line: Data) {
                guard let text = String(data: line, encoding: .utf8) ?? String(data: line, encoding: .isoLatin1) else { return }
                guard let bracket = text.firstIndex(of: "["), let space = text[..<bracket].lastIndex(of: " ") else { return }
                if text[text.index(after: space)..<bracket].contains(process) { print(text) }
            }
            while Date() < deadline {
                let left = deadline.timeIntervalSinceNow
                guard left > 0, let chunk = try? await withTimeout(left, "the log") { try await stream.readSome(max: 65536) }, !chunk.isEmpty else { break }
                pending.append(chunk)
                while let cut = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x00 }) {
                    emit(pending[pending.startIndex..<cut])
                    pending = Data(pending[pending.index(after: cut)...])
                }
            }
            stream.close()
        }
    }

    /// `lockdown get <domain|-> <key|->` or `lockdown set <domain> <key> true|false|<string>`:
    /// lockdownd requests through the trusted remote lockdown service in the RSD list.
    static func lockdown(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let name = "com.apple.mobile.lockdown.remote.trusted"
            guard let service = session.info.service(name) else { throw CoreDeviceError.serviceNotListed(name) }
            let raw = try await target.dial(service.port)
            let (stream, replies) = try await ServiceCheckin.run(on: raw)
            print("checkin: \(replies.last ?? [:])")
            let reader = StreamReader(stream)
            func send(_ request: [String: Any]) async throws -> [String: Any] {
                try await stream.write(try PlistFraming.frame(request))
                return try await withTimeout(5, "the lockdown reply") { try await PlistFraming.read(from: reader) }
            }
            let rest = target.rest
            guard let verb = rest.first else {
                RSDCommands.usage("linktool lockdown get <domain|-> <key|-> | set <domain> <key> <value>")
                return
            }
            var request: [String: Any] = ["Label": "linktool", "Request": verb == "set" ? "SetValue" : "GetValue"]
            if rest.count > 1, rest[1] != "-" { request["Domain"] = rest[1] }
            if rest.count > 2, rest[2] != "-" { request["Key"] = rest[2] }
            if verb == "set", rest.count > 3 {
                let value = rest[3]
                request["Value"] = value == "true" ? true as Any : value == "false" ? false as Any : value as Any
            }
            print(try await send(request))
            stream.close()
        }
    }

    struct Target {
        var host: String
        var rsdPort: UInt16
        var trace: Bool
        var withStream: Bool
        var rest: [String]
        var options: [String: String]
        /// Our own tunnel, when the command was given `--record` and `--wifi`.
        var tunnel: Tunnel?

        var dial: DeviceDialer {
            if let tunnel {
                return { port in try await tunnel.connect(port: port) }
            }
            let host = self.host
            return { port in try await SocketStream.connect(host: host, port: port) }
        }

        var log: ((String) -> Void)? { trace ? { print("· " + $0) } : nil }

        func session() async throws -> RSDSession {
            try await RSDClient.connect(on: try await dial(rsdPort), hostUUID: options["host-uuid"].flatMap(UUID.init(uuidString:)) ?? UUID(),
                                        sendHandshake: options["handshake"] == "yes", log: log)
        }
    }

    static func parse(_ arguments: [String]) -> Target? {
        var options: [String: String] = [:]
        var rest: [String] = []
        var trace = false
        var withStream = false
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            if a == "--trace" {
                trace = true
            } else if a == "--with-stream" {
                withStream = true
            } else if a.hasPrefix("--"), i + 1 < arguments.count {
                options[String(a.dropFirst(2))] = arguments[i + 1]
                i += 1
            } else {
                rest.append(a)
            }
            i += 1
        }
        let env = ProcessInfo.processInfo.environment
        if options["record"] != nil, options["wifi"] != nil {
            return Target(host: "", rsdPort: 0, trace: trace, withStream: withStream, rest: rest, options: options)
        }
        guard let host = options["host"] ?? env["LINK_HOST"],
              let port = UInt16(options["rsd"] ?? env["LINK_RSD_PORT"] ?? "") else {
            RSDCommands.usage("name the device with --host <tunnel address> --rsd <port>, or LINK_HOST and LINK_RSD_PORT (linktool find-rsd prints them)")
            return nil
        }
        return Target(host: host, rsdPort: port, trace: trace, withStream: withStream, rest: rest, options: options)
    }

    /// Runs `body` with the device's service list, keeping the RSD connection (and so the listed
    /// ports) open until it returns.
    static func run(_ arguments: [String], _ body: (Target, RSDSession) async throws -> Void) async {
        guard var target = parse(arguments) else { return }
        var control: ControlChannel?
        defer {
            target.tunnel?.close()
            control?.close()
        }
        do {
            if let recordPath = target.options["record"], let wifi = target.options["wifi"] {
                let parts = wifi.split(separator: ":")
                guard parts.count == 2, let port = UInt16(parts[1]) else {
                    RSDCommands.usage("--wifi <phone address>:<remote pairing port>, for example 10.0.0.184:49152")
                    return
                }
                let record = try PairRecord.load(URL(fileURLWithPath: recordPath))
                let opened = try await DeviceTunnel.open(host: String(parts[0]), port: port, record: record, log: target.log ?? { _ in })
                target.tunnel = opened.tunnel
                control = opened.control
                target.rsdPort = opened.tunnel.parameters.serverRSDPort
                print("our tunnel is up; RSD at [\(opened.tunnel.parameters.serverAddress)]:\(target.rsdPort)")
            }
            let session = try await target.session()
            do {
                try await body(target, session)
                await session.close()
            } catch {
                await session.close()
                throw error
            }
        } catch {
            print("failed: \(error)")
        }
    }

    // MARK: Finding the device

    #if os(macOS)
    /// `find-rsd`: the tunnel address devicectl reports and the RSD port among the Mac's open
    /// connections to it, checked with an RSD handshake.
    static func findRSD(_ arguments: [String]) async {
        guard let address = tunnelAddress() else {
            print("no CoreDevice tunnel is up; run a devicectl command against the phone first")
            return
        }
        let ports = remotePorts(to: address)
        print("tunnel address \(address); ports with open connections: \(ports.map(String.init).joined(separator: " "))")
        for port in ports {
            do {
                let stream = try await SocketStream.connect(host: address, port: port, timeout: 3)
                let info = try await RSDClient.discover(on: stream, timeout: 3)
                print("RSD is on port \(port): \(info.services.count) services, \(info.properties["ProductType"]?.string ?? "?") \(info.properties["OSVersion"]?.string ?? "?")")
                print("export LINK_HOST=\(address) LINK_RSD_PORT=\(port)")
                return
            } catch {
                print("port \(port): \(error)")
            }
        }
        print("no RSD found among those ports")
    }

    static func shell(_ path: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func tunnelAddress() -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("linktool-devices-\(getpid()).json")
        _ = shell("/usr/bin/xcrun", ["devicectl", "list", "devices", "-j", file.path])
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = (json["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return nil }
        for device in devices {
            if let c = device["connectionProperties"] as? [String: Any], c["tunnelState"] as? String == "connected",
               let address = c["tunnelIPAddress"] as? String {
                return address
            }
        }
        return nil
    }

    /// Remote ports of the Mac's TCP connections to `address`, from netstat.
    static func remotePorts(to address: String) -> [UInt16] {
        let prefix = address.hasSuffix("::1") ? String(address.dropLast(1)) : address
        let lines = shell("/usr/sbin/netstat", ["-an", "-p", "tcp", "-f", "inet6"]).split(separator: "\n")
        var ports: [UInt16] = []
        for line in lines where line.contains("ESTABLISHED") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 5 else { continue }
            let foreign = String(fields[4])
            guard foreign.hasPrefix(prefix), let dot = foreign.lastIndex(of: "."), let port = UInt16(foreign[foreign.index(after: dot)...]) else { continue }
            if !ports.contains(port) { ports.append(port) }
        }
        return ports.sorted { a, b in a < 60000 && b >= 60000 ? true : (a >= 60000 && b < 60000 ? false : a < b) }
    }
    #endif

    // MARK: Handshake-only probes

    /// `ports [service ...] [--rounds n] [--wait s]`: TCP-connects to listed ports, sending nothing,
    /// to see which ones accept while the RSD connection is open.
    static func ports(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let names = target.rest.isEmpty ? [AppService.serviceName, UniversalHIDService.serviceName, "com.apple.coredevice.deviceinfo",
                                               AXAuditService.rsdServiceName] : target.rest
            do {
                let received = try await withTimeout(Double(target.options["watch"] ?? "3") ?? 3, "more RSD messages") { try await session.connection.receive() }
                print("RSD sent more: stream \(received.streamID) flags \(received.message.flags) \(received.message.body.map { XPCDescribe.render($0, indent: 0) } ?? "no body")")
            } catch {
                print("RSD after the handshake: \(error)")
            }
            let rounds = Int(target.options["rounds"] ?? "2") ?? 2
            let wait = Double(target.options["wait"] ?? "3") ?? 3
            for round in 1...rounds {
                for name in names {
                    guard let service = info.service(name) else { continue }
                    let started = Date()
                    do {
                        let stream = try await SocketStream.connect(host: target.host, port: service.port, timeout: 3)
                        print("round \(round) \(name) port \(service.port): accepted after \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
                        stream.close()
                    } catch {
                        print("round \(round) \(name) port \(service.port): \(error) after \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
                    }
                }
                try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            }
        }
    }

    /// `probe [service ...]`: opens each service and reports what it sends unprompted, sending no requests.
    static func probe(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let names = target.rest.isEmpty ? [
                AppService.serviceName, UniversalHIDService.serviceName, IndigoHIDService.serviceName,
                "com.apple.coredevice.hid.universalhid", "com.apple.coredevice.displayservice",
                "com.apple.coredevice.deviceinfo", "com.apple.coredevice.screencaptureservice",
                AXRemoteService.serviceName, AXAuditService.rsdServiceName,
            ] : target.rest
            for name in names {
                guard let service = info.service(name) else {
                    print("\(name): not listed")
                    continue
                }
                print("\(name) (port \(service.port), \(service.usesRemoteXPC ? "remotexpc" : "checkin")):")
                do {
                    if service.name == AXRemoteService.serviceName {
                        try await probeDTX(try await target.dial(service.port), target: target)
                    } else if service.usesRemoteXPC {
                        try await probeRemoteXPC(service, target: target)
                    } else {
                        try await probeCheckin(service, target: target)
                    }
                } catch {
                    print("  failed: \(error)")
                }
            }
        }
    }

    static func probeRemoteXPC(_ service: RSDService, target: Target) async throws {
        let connection = try await DeviceService.connect(service, dial: target.dial, log: target.log)
        print("  HTTP/2 and RemoteXPC channels set up")
        var count = 0
        while count < 4 {
            do {
                let received = try await withTimeout(2, "a message") { try await connection.receive() }
                count += 1
                let body = received.message.body.map { XPCDescribe.render($0, indent: 2) } ?? "no body"
                print("  stream \(received.streamID) flags \(received.message.flags) id \(received.message.messageID): \(body)")
            } catch {
                break
            }
        }
        if count <= 3 { print("  nothing past the channel setup") }
        await connection.close()
    }

    static func probeCheckin(_ service: RSDService, target: Target) async throws {
        let raw = try await target.dial(service.port)
        let (stream, replies) = try await ServiceCheckin.run(on: raw)
        print("  checkin: \(replies.map { ($0["Request"] as? String) ?? "?" }.joined(separator: ", "))")
        try await probeDTX(stream, target: target)
    }

    static func probeDTX(_ stream: ByteStream, target: Target) async throws {
        let connection = DTXConnection(stream: stream)
        if let log = target.log { await connection.setLog(log) }
        await connection.answer("hostAPIVersion", with: NSNumber(value: 7))
        try await connection.start()
        do {
            let caps = try await connection.waitForCapabilities(timeout: 3)
            print("  DTX capabilities: \(caps.keys.sorted().map { "\($0)=\(caps[$0]!)" }.joined(separator: ", "))")
        } catch {
            print("  no DTX capabilities: \(error)")
        }
        await connection.close()
    }

    // MARK: Apps

    static func apps(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            guard let service = info.service(AppService.serviceName) else { throw CoreDeviceError.serviceNotListed(AppService.serviceName) }
            let connection = try await DeviceService.connect(service, dial: target.dial, log: target.log)
            let apps = try await AppService(connection: connection, features: service.features).apps()
            for app in apps {
                print("\(app.bundleIdentifier)  \(app.name ?? "")  \(app.version ?? "")")
            }
            print("\(apps.count) apps")
            await connection.close()
        }
    }

    // MARK: Device info

    static func display(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let connection = try await DeviceService.connect(named: DeviceInfoService.serviceName, in: session.info, dial: target.dial, log: target.log)
            let info = try await DeviceInfoService(connection: connection).displayInfo()
            print(XPCDescribe.render(info, indent: 0))
            if let size = DeviceInfoService.pointSize(in: info) { print("main display: \(size.width) x \(size.height) points") }
            await connection.close()
        }
    }

    // MARK: Input

    /// A point from the command line: fractions of the screen if both are at most 1, else points
    /// on a screen of `--size WxH` (the device's display info, or 402x874 for the iPhone 16 Pro).
    static func point(_ xs: String, _ ys: String, options: [String: String]) -> (Double, Double)? {
        guard let x = Double(xs), let y = Double(ys) else { return nil }
        if x <= 1 && y <= 1 { return (x, y) }
        let size = (options["size"] ?? "402x874").split(separator: "x").compactMap { Double($0) }
        guard size.count == 2 else { return nil }
        return (x / size[0], y / size[1])
    }

    static func withUniversalHID(_ target: Target, _ info: RSDPeerInfo, _ body: (UniversalHIDService) async throws -> Void) async throws {
        let connection = try await DeviceService.connect(named: UniversalHIDService.serviceName, in: info, dial: target.dial, log: target.log)
        try await body(UniversalHIDService(connection: connection))
        try await Task.sleep(nanoseconds: 200_000_000)
        await connection.close()
    }

    static func hidServices(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            try await withUniversalHID(target, info) { hid in
                for d in try await hid.connectedServices() {
                    print(String(format: "0x%llx  ", d.serviceID) + "\(d.product ?? "-")  page \(d.primaryUsagePage ?? -1) usage \(d.primaryUsage ?? -1)  display \(d.displayUUID ?? "-")")
                }
            }
        }
    }

    /// The options with `size` filled in from the device's display info when points are given without one.
    static func sizedOptions(_ target: Target, _ info: RSDPeerInfo, values: [String]) async -> [String: String] {
        var options = target.options
        guard options["size"] == nil, values.contains(where: { (Double($0) ?? 0) > 1 }) else { return options }
        if let connection = try? await DeviceService.connect(named: DeviceInfoService.serviceName, in: info, dial: target.dial, log: target.log) {
            if let display = try? await DeviceInfoService(connection: connection).displayInfo(), let size = DeviceInfoService.pointSize(in: display) {
                options["size"] = "\(size.width)x\(size.height)"
            }
            await connection.close()
        }
        return options
    }

    static func hexID(_ text: String?) -> UInt64? {
        text.flatMap { UInt64($0.replacingOccurrences(of: "0x", with: ""), radix: 16) }
    }

    /// Opens a touch session for a command: `--route indigo` picks the Indigo service, `--with-stream`
    /// runs the screen stream on a kernel UDP socket while the input is sent.
    static func withTouch(_ target: Target, _ session: RSDSession, _ body: (TouchSession) async throws -> Void) async throws {
        let route = TouchSession.Route(rawValue: target.options["route"] ?? "universalhid") ?? .universalHID
        let host = target.host
        let bind: DatagramBinder? = target.withStream ? { try KernelDatagramSocket.bind(toward: host) } : nil
        let touch = try await TouchSession.open(session: session, deviceAddress: host, dial: target.dial, route: route, bind: bind, log: target.log)
        do {
            try await body(touch)
            if let counts = await touch.streamCounts() {
                print("stream: \(counts.rtpPackets) RTP packets, \(counts.rtpBytes) bytes, \(counts.frames) frames, \(counts.rtcpPackets) RTCP in, \(counts.reportsSent) reports out")
            }
            await touch.close()
        } catch {
            await touch.close()
            throw error
        }
    }

    static func tap(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let options = await sizedOptions(target, session.info, values: target.rest)
            guard target.rest.count == 2, let (x, y) = point(target.rest[0], target.rest[1], options: options) else {
                RSDCommands.usage("linktool tap <x> <y> [--size WxH] [--route indigo] [--service 0x101] [--with-stream]")
                return
            }
            try await withTouch(target, session) { try await $0.tap(x: x, y: y, serviceID: hexID(target.options["service"]) ?? UniversalHIDService.mainTouchscreenID) }
            print(String(format: "tapped at %.4f, %.4f of the screen", x, y))
        }
    }

    static func swipe(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let options = await sizedOptions(target, session.info, values: target.rest)
            guard target.rest.count == 4, let a = point(target.rest[0], target.rest[1], options: options),
                  let b = point(target.rest[2], target.rest[3], options: options) else {
                RSDCommands.usage("linktool swipe <x1> <y1> <x2> <y2> [--size WxH] [--route indigo] [--with-stream]")
                return
            }
            try await withTouch(target, session) { try await $0.swipe(from: a, to: b) }
            print("swiped")
        }
    }

    static func type(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let text = target.rest.joined(separator: " ")
            guard !text.isEmpty else {
                RSDCommands.usage("linktool type <text> [--service 0x200] [--with-stream]")
                return
            }
            try await withTouch(target, session) { touch in
                let untypeable = try await touch.type(text, serviceID: hexID(target.options["service"]))
                print("typed \(text.count - untypeable.count) characters" + (untypeable.isEmpty ? "" : "; no key for: \(String(untypeable))"))
            }
        }
    }

    // MARK: Screen

    /// `stream [seconds]`: runs the screen stream and reports what arrives, without decoding it.
    static func stream(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let seconds = Double(target.rest.first ?? "10") ?? 10
            let host = target.host
            let stream = try await ScreenStream.start(session: session, deviceAddress: host, dial: target.dial,
                                                      bind: { try KernelDatagramSocket.bind(toward: host) }, log: target.log)
            print("stream started (offer from \(stream.offerSource)): RTCP port \(stream.started.rtcpPort.map(String.init) ?? "-"), sender port \(stream.started.senderPort.map(String.init) ?? "-")")
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let c = await stream.receiver.counts
                print("\(c.rtpPackets) RTP packets, \(c.rtpBytes) bytes, \(c.frames) frames, \(c.rtcpPackets) RTCP in, \(c.reportsSent) reports out")
            }
            await stream.stop()
        }
    }

    static func mediaInfo(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let connection = try await DeviceService.connect(named: DisplayService.serviceName, in: session.info, dial: target.dial, log: target.log)
            let display = DisplayService(connection: connection)
            print("support: " + XPCDescribe.render(try await display.supportInfo(), indent: 0))
            print("status: " + XPCDescribe.render(try await display.status(), indent: 0))
            await connection.close()
        }
    }

    /// `shot <out.png>`: a screenshot through the screen capture service, which doesn't flash the screen.
    static func shot(_ arguments: [String]) async {
        await run(arguments) { target, session in
            guard let path = target.rest.first else {
                RSDCommands.usage("linktool shot <out.png>")
                return
            }
            let connection = try await DeviceService.connect(named: ScreenCaptureService.serviceName, in: session.info, dial: target.dial, log: target.log)
            let shot = try await ScreenCaptureService(connection: connection).capture(displayUniqueID: target.options["display"])
            try shot.image.write(to: URL(fileURLWithPath: path))
            print("wrote \(shot.image.count) bytes (\(shot.format ?? "png")) to \(path)")
            await connection.close()
        }
    }

    static func processes(_ arguments: [String]) async {
        await run(arguments) { target, session in
            guard let service = session.info.service(AppService.serviceName) else { throw CoreDeviceError.serviceNotListed(AppService.serviceName) }
            let connection = try await DeviceService.connect(service, dial: target.dial, log: target.log)
            for process in try await AppService(connection: connection).processes() {
                let pid = process["processIdentifier"]?.int.map(String.init) ?? "?"
                let path = process["executableURL"]?["relative"]?.string ?? process["executableURL"]?.string ?? XPCDescribe.render(process, indent: 1)
                print("\(pid)  \(path)")
            }
            await connection.close()
        }
    }

    static func press(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let buttons: [String: IndigoHIDService.Button] = ["home": .home, "lock": .lock, "volumeup": .volumeUp, "volumedown": .volumeDown]
            guard let name = target.rest.first?.lowercased(), let button = buttons[name] else {
                RSDCommands.usage("linktool press home|lock|volumeup|volumedown")
                return
            }
            let connection = try await DeviceService.connect(named: IndigoHIDService.serviceName, in: info, dial: target.dial, log: target.log)
            try await IndigoHIDService(connection: connection).press(button)
            try await Task.sleep(nanoseconds: 200_000_000)
            await connection.close()
            print("pressed \(name)")
        }
    }

    // MARK: Accessibility

    /// `ax-tree [--pid n]`: the element tree with roles, labels and frames from remoteAXService,
    /// rooted at the app with that pid or at the frontmost app.
    static func axTree(_ arguments: [String]) async {
        await run(arguments) { target, session in
            guard let service = session.info.service(AXRemoteService.serviceName) else { throw CoreDeviceError.serviceNotListed(AXRemoteService.serviceName) }
            let (ax, version) = try await AXTranslatorClient.open(service, dial: target.dial, log: target.log)
            print("device API version: \(version.map { "\($0)" } ?? "-")")
            let root: AXPTranslation?
            if let pid = target.options["pid"].flatMap(Int32.init) {
                root = try await ax.application(pid: pid)
            } else {
                root = try await ax.frontmostApplication()
            }
            guard let root else {
                print("the translator returned no application element")
                await ax.close()
                return
            }
            let elements = try await ax.tree(from: root, maxElements: Int(target.options["max"] ?? "600") ?? 600)
            for e in elements {
                let indent = String(repeating: "  ", count: e.depth)
                let frame = e.frame.map { $0.isNull ? "no frame" : String(format: "(%.0f,%.0f %.0fx%.0f)", $0.minX, $0.minY, $0.width, $0.height) } ?? "-"
                let words = [e.label, e.descriptionText, e.value, e.identifier.map { "#" + $0 }].compactMap { $0 }.filter { !$0.isEmpty }
                print("\(indent)role \(e.role.map(String.init) ?? "-")  \(frame)  \(words.joined(separator: " | "))")
            }
            print("\(elements.count) elements")
            await ax.close()
        }
    }

    static func axDump(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            guard let service = info.service(AXAuditService.rsdServiceName) else { throw CoreDeviceError.serviceNotListed(AXAuditService.rsdServiceName) }
            let (ax, _) = try await AXAuditService.open(service, dial: target.dial, log: target.log)
            let elements = try await ax.elements()
            for (i, element) in elements.enumerated() {
                print("\(i + 1). \(element.caption ?? "(no caption)")")
                if target.options["verbose"] != nil {
                    print("     " + String(describing: element.raw).replacingOccurrences(of: "\n", with: "\n     "))
                }
            }
            print("\(elements.count) elements")
            await ax.connection.close()
        }
    }
}
