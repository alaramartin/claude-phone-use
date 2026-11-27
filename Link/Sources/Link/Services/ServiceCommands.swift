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
    }

    struct Target {
        var host: String
        var rsdPort: UInt16
        var trace: Bool
        var rest: [String]
        var options: [String: String]

        var dial: DeviceDialer {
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
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            if a == "--trace" {
                trace = true
            } else if a.hasPrefix("--"), i + 1 < arguments.count {
                options[String(a.dropFirst(2))] = arguments[i + 1]
                i += 1
            } else {
                rest.append(a)
            }
            i += 1
        }
        let env = ProcessInfo.processInfo.environment
        guard let host = options["host"] ?? env["LINK_HOST"],
              let port = UInt16(options["rsd"] ?? env["LINK_RSD_PORT"] ?? "") else {
            RSDCommands.usage("name the device with --host <tunnel address> --rsd <port>, or LINK_HOST and LINK_RSD_PORT (linktool find-rsd prints them)")
            return nil
        }
        return Target(host: host, rsdPort: port, trace: trace, rest: rest, options: options)
    }

    /// Runs `body` with the device's service list, keeping the RSD connection (and so the listed
    /// ports) open until it returns.
    static func run(_ arguments: [String], _ body: (Target, RSDSession) async throws -> Void) async {
        guard let target = parse(arguments) else { return }
        do {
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

    static func tap(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let options = await sizedOptions(target, info, values: target.rest)
            guard target.rest.count == 2, let (x, y) = point(target.rest[0], target.rest[1], options: options) else {
                RSDCommands.usage("linktool tap <x> <y> [--size WxH] [--route indigo] [--service 0x101]")
                return
            }
            if target.options["route"] == "indigo" {
                    let connection = try await DeviceService.connect(named: IndigoHIDService.serviceName, in: info, dial: target.dial, log: target.log)
                try await IndigoHIDService(connection: connection).tap(x: x, y: y)
                try await Task.sleep(nanoseconds: 200_000_000)
                await connection.close()
            } else {
                let service = target.options["service"].flatMap { UInt64($0.replacingOccurrences(of: "0x", with: ""), radix: 16) } ?? UniversalHIDService.mainTouchscreenID
                try await withUniversalHID(target, info) { try await $0.tap(x: x, y: y, serviceID: service) }
            }
            print(String(format: "tapped at %.4f, %.4f of the screen", x, y))
        }
    }

    static func swipe(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let options = await sizedOptions(target, info, values: target.rest)
            guard target.rest.count == 4, let a = point(target.rest[0], target.rest[1], options: options),
                  let b = point(target.rest[2], target.rest[3], options: options) else {
                RSDCommands.usage("linktool swipe <x1> <y1> <x2> <y2> [--size WxH]")
                return
            }
            try await withUniversalHID(target, info) { try await $0.swipe(from: a, to: b) }
            print("swiped")
        }
    }

    static func type(_ arguments: [String]) async {
        await run(arguments) { target, session in
            let info = session.info
            let text = target.rest.joined(separator: " ")
            guard !text.isEmpty else {
                RSDCommands.usage("linktool type <text> [--service 0x200]")
                return
            }
            try await withUniversalHID(target, info) { hid in
                var service = target.options["service"].flatMap { UInt64($0.replacingOccurrences(of: "0x", with: ""), radix: 16) }
                if service == nil {
                    service = (try? await hid.connectedServices())?.first(where: \.isKeyboard)?.serviceID
                }
                let untypeable = try await hid.type(text, serviceID: service ?? UniversalHIDService.keyboardID)
                print("typed \(text.count - untypeable.count) characters" + (untypeable.isEmpty ? "" : "; no key for: \(String(untypeable))"))
            }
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
