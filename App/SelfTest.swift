import Foundation
import Link
import Network
import UIKit

/// Connection experiments against the phone's own developer services, run at launch when the
/// app is started with `PHONEUSE_SELFTEST=1`. Each line goes to lab.log with the prefix `selftest`.
enum SelfTest {
    static func runIfAsked() {
        guard ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST"] == "1" else { return }
        Task.detached {
            await run()
            await PhoneControl.shared.stop()
        }
    }

    static func say(_ line: String) { Lab.log("selftest " + line) }

    /// Every address on every interface, with link-local IPv6 addresses scoped to their interface.
    static func addresses() -> [(interface: String, host: String)] {
        var found: [(String, String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            var text = String(cString: host)
            if text.hasPrefix("fe80:"), !text.contains("%") { text += "%" + name }
            found.append((name, text))
        }
        return found
    }

    /// Connects and waits two seconds without sending: does the phone close it by itself?
    static func idle(_ host: String, _ port: UInt16) async -> String {
        do {
            let stream = try await BSDStream.connect(host: host, port: port, timeout: 3)
            defer { stream.close() }
            do {
                let data = try await withTimeout(2, "idle read") { try await stream.readSome(max: 4096) }
                return data.isEmpty ? "opened, then closed by the phone with no data sent" : "opened, phone sent \(data.count) bytes unasked"
            } catch StreamError.timedOut {
                return "opened and stayed open 2 s"
            } catch {
                return "opened, then \(error)"
            }
        } catch {
            return "no connection: \(error)"
        }
    }

    static func handshake(_ host: String, _ port: UInt16) async -> String {
        do {
            let stream = try await BSDStream.connect(host: host, port: port, timeout: 3)
            defer { stream.close() }
            let channel = ControlChannel(transport: FramedTransport(stream))
            let reply = try await withTimeout(4, "handshake") { try await channel.handshake() }
            return "handshake answered: \(reply.raw)".prefix(400).description
        } catch {
            return "handshake: \(error)"
        }
    }

    static func rsd(_ host: String) async -> String {
        do {
            let stream = try await BSDStream.connect(host: host, port: RSDClient.port, timeout: 3)
            let info = try await RSDClient.discover(on: stream, timeout: 4)
            return "RSD answered with \(info.services.count) services: \(info.services.map(\.name).sorted().joined(separator: ", "))"
        } catch {
            return "RSD: \(error)"
        }
    }

    /// Connects over a chosen interface type, timing the connect, then waits two seconds without
    /// sending to see whether the phone keeps the connection.
    static func viaInterface(_ type: NWInterface.InterfaceType, _ host: String, _ port: UInt16) async -> String {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = type
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        let start = Date()
        let opened: String = await withCheckedContinuation { continuation in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let path = connection.currentPath
                    let interface = path?.availableInterfaces.first.map { "\($0.name)" } ?? "?"
                    let local = connection.currentPath?.localEndpoint.map { "\($0)" } ?? "?"
                    once.run { continuation.resume(returning: String(format: "connected in %.1f ms via %@ from %@", Date().timeIntervalSince(start) * 1000, interface, local)) }
                case .failed(let error): once.run { continuation.resume(returning: "failed: \(error)") }
                case .waiting(let error): once.run { continuation.resume(returning: "waiting: \(error)") }
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { once.run { continuation.resume(returning: "no connection within 6 s") } }
        }
        guard opened.hasPrefix("connected") else { connection.cancel(); return opened }
        let after: String = await withCheckedContinuation { continuation in
            let once = OnceFlag()
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                once.run {
                    if let error { continuation.resume(returning: "then \(error)") }
                    else if let data, !data.isEmpty { continuation.resume(returning: "then the phone sent \(data.count) bytes") }
                    else { continuation.resume(returning: complete ? "then closed by the phone" : "then empty read") }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { once.run { continuation.resume(returning: "and it stayed open 2 s") } }
        }
        connection.cancel()
        return opened + ", " + after
    }

    final class OnceFlag: @unchecked Sendable {
        private var done = false
        private let lock = NSLock()
        func run(_ body: () -> Void) {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    static func crossInterface(_ all: [(interface: String, host: String)]) async {
        let wifiGlobal = all.filter { $0.interface == "en0" && $0.host.contains(":") && !$0.host.hasPrefix("fe80") }.map(\.host)
        let cellularGlobal = all.filter { $0.interface.hasPrefix("pdp_ip") && $0.host.contains(":") && !$0.host.hasPrefix("fe80") }.map(\.host)
        for host in wifiGlobal {
            say("cellular out to Wi-Fi \(host) port 49152: \(await viaInterface(.cellular, host, 49152))")
        }
        for host in cellularGlobal {
            say("Wi-Fi out to cellular \(host) port 49152: \(await viaInterface(.wifi, host, 49152))")
        }
        say("cellular out to Wi-Fi 10.0.0.184 port 49152: \(await viaInterface(.cellular, "10.0.0.184", 49152))")
    }

    /// One lockdown request over a connected socket: a 4-byte big-endian length, then an XML plist.
    static func lockdownRequest(_ fd: Int32, _ request: [String: Any]) -> String {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0) else { return "could not encode" }
        var length = UInt32(body.count).bigEndian
        var packet = Data(bytes: &length, count: 4)
        packet.append(body)
        let sent = packet.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == packet.count else { return "send failed: \(String(cString: strerror(errno)))" }
        var timeout = timeval(tv_sec: 4, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        func read(_ count: Int) -> Data? {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while data.count < count {
                let got = recv(fd, &buffer, min(buffer.count, count - data.count), 0)
                if got <= 0 { return nil }
                data.append(buffer, count: got)
            }
            return data
        }
        guard let header = read(4) else { return "no reply: \(String(cString: strerror(errno)))" }
        let size = header.reduce(0) { $0 << 8 | Int($1) }
        guard size < 1_000_000, let reply = read(size) else { return "short reply" }
        guard let plist = try? PropertyListSerialization.propertyList(from: reply, format: nil) else { return "reply is not a plist" }
        return "\(plist)".replacingOccurrences(of: "\n", with: " ")
    }

    /// Can this app reach lockdownd itself, over its Unix socket or its TCP port?
    static func lockdown() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = "/var/run/lockdown.sock"
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if connected != 0 {
            say("lockdown unix socket: connect failed, errno \(errno) \(String(cString: strerror(errno)))")
        } else {
            say("lockdown unix socket: connected")
            say("lockdown QueryType: " + lockdownRequest(fd, ["Request": "QueryType", "Label": "phoneuse"]))
            say("lockdown GetValue ProductVersion: " + lockdownRequest(fd, ["Request": "GetValue", "Key": "ProductVersion", "Label": "phoneuse"]))
            say("lockdown StartService mobile_image_mounter: " + lockdownRequest(fd, ["Request": "StartService", "Service": "com.apple.mobile.mobile_image_mounter", "Label": "phoneuse"]))
        }
        close(fd)
        let hosts = ["127.0.0.1"] + addresses().filter { !$0.host.contains(":") && $0.interface != "lo0" }.map(\.host)
        for host in hosts {
            let tcp = socket(AF_INET, SOCK_STREAM, 0)
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(tcp, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var inet = sockaddr_in()
            inet.sin_family = sa_family_t(AF_INET)
            inet.sin_port = UInt16(62078).bigEndian
            inet_pton(AF_INET, host, &inet.sin_addr)
            let result = withUnsafePointer(to: &inet) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(tcp, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if result == 0 {
                say("lockdown tcp \(host): connected; QueryType: " + lockdownRequest(tcp, ["Request": "QueryType", "Label": "phoneuse"]))
                say("lockdown tcp \(host) GetValue ProductVersion: " + lockdownRequest(tcp, ["Request": "GetValue", "Key": "ProductVersion", "Label": "phoneuse"]))
            } else {
                say("lockdown tcp \(host): connect failed, errno \(errno) \(String(cString: strerror(errno)))")
            }
            close(tcp)
        }
    }

    static func callback(_ body: (@escaping (Error?) -> Void) -> Void) async -> String {
        await withCheckedContinuation { continuation in
            let once = OnceFlag()
            body { error in once.run { continuation.resume(returning: error.map { "failed: \($0)" } ?? "done") } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.run { continuation.resume(returning: "no answer within 15 s") } }
        }
    }

    /// Opens a session with the phone's UI testing daemon from inside this app and drives the
    /// screen through it: Automation Mode, a screenshot of this app, Home, a home screen swipe
    /// there and back, then this app again.
    static func automation() async {
        say("automation frameworks: " + DaemonAutomation.loadFrameworks())
        await MainActor.run { KeepAwake.shared.setOn(true) }
        let session: AnyObject? = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: DaemonAutomation.session(log: { say("automation " + $0) }) as AnyObject?)
            }
        }
        guard let session else { say("automation: no session"); return }
        do {
            try DaemonAutomation.enableMode(session)
            say("automation mode: on")
        } catch {
            say("automation mode: \(error)")
        }
        let shot: String = await withCheckedContinuation { continuation in
            let once = OnceFlag()
            DaemonAutomation.screenshot(session) { png, error in
                once.run {
                    if let png {
                        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        try? png.write(to: docs.appendingPathComponent("automation-shot.png"))
                        continuation.resume(returning: "\(png.count) bytes, saved as automation-shot.png")
                    } else {
                        continuation.resume(returning: "failed: \(error.map { "\($0)" } ?? "no data")")
                    }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.run { continuation.resume(returning: "no answer within 15 s") } }
        }
        say("automation screenshot: \(shot)")
        say("automation home button: \(await callback { DaemonAutomation.press(session, button: 1, completion: $0) })")
        try? await Task.sleep(for: .seconds(1.5))
        let size = await MainActor.run { UIScreen.main.bounds.size }
        let y = size.height * 0.5
        say("automation swipe to the next page: \(await callback { DaemonAutomation.swipe(session, from: CGPoint(x: size.width * 0.85, y: y), to: CGPoint(x: size.width * 0.15, y: y), duration: 0.25, completion: $0) })")
        try? await Task.sleep(for: .seconds(1.5))
        say("automation swipe back: \(await callback { DaemonAutomation.swipe(session, from: CGPoint(x: size.width * 0.15, y: y), to: CGPoint(x: size.width * 0.85, y: y), duration: 0.25, completion: $0) })")
        try? await Task.sleep(for: .seconds(1.5))
        say("automation open Claude Phone: \(await callback { DaemonAutomation.launch(session, bundleID: "dev.alara.phoneuse", completion: $0) })")
        say("done")
    }

    /// Reads this app's own screen, finds what is under a few points, then reads the home screen
    /// page. Only labels of home screen icons are logged.
    static func read() async {
        let control = PhoneControl.shared
        await MainActor.run { KeepAwake.shared.setOn(true) }
        do {
            _ = try await control.start()
            say("read: session open, Automation Mode on")
            for line in await control.log where !line.hasPrefix("frameworks") { say("read log: " + line) }
        } catch {
            say("read: \(error)")
            for line in await control.log { say("read log: " + line) }
            say("done")
            return
        }
        let size = await MainActor.run { UIScreen.main.bounds.size }
        do {
            let started = Date()
            let own = try await control.elements(pid: getpid())
            let screen = Screen(bundleID: "dev.alara.phoneuse", elements: own, size: size)
            say("read own screen: \(own.count) elements, \(screen.visible.count) shown, \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            for line in screen.description.split(separator: "\n") { say("read own: " + line) }
            for point in [CGPoint(x: size.width / 2, y: size.height / 2), CGPoint(x: size.width / 2, y: 120), CGPoint(x: size.width / 2, y: size.height - 120)] {
                let hit = screen.element(at: point)
                say("read under \(Int(point.x)),\(Int(point.y)): " + (hit.map { "\($0.typeName) \"\($0.text)\" at \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "nothing"))
            }
        } catch {
            say("read own screen: \(error)")
        }
        do {
            let front = try await control.app(at: CGPoint(x: size.width / 2, y: size.height / 2))
            say("read front app: \(front.bundleID) pid \(front.pid), own pid \(getpid())")
        } catch {
            say("read front app: \(error)")
        }
        do {
            try await control.press(1)
            try? await Task.sleep(for: .seconds(1.5))
            let front = try await control.app(at: CGPoint(x: size.width / 2, y: size.height / 2))
            say("read home front app: \(front.bundleID) pid \(front.pid)")
            let started = Date()
            let home = Screen(bundleID: front.bundleID, elements: try await control.elements(pid: front.pid), size: size)
            say("read home screen: \(home.elements.count) elements, \(home.visible.count) shown, \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            let icons = home.visible.filter { $0.typeName == "icon" }
            say("read home icons: " + icons.map { "\"\($0.label ?? "")\" at \(Int($0.frame.midX)),\(Int($0.frame.midY))" }.joined(separator: "; "))
            say("read home kinds: " + Dictionary(grouping: home.visible, by: \.typeName).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
            if let mine = home.find("Claude Phone").first {
                say("read found Claude Phone icon at \(Int(mine.center.x)),\(Int(mine.center.y)); tapping it")
                try await control.tap(mine.center)
                try? await Task.sleep(for: .seconds(1.5))
                let back = try await control.app(at: CGPoint(x: size.width / 2, y: size.height / 2))
                say("read after tapping the icon: \(back.bundleID)")
            } else {
                try await control.open("dev.alara.phoneuse")
                say("read: no Claude Phone icon found, opened it by bundle id")
            }
        } catch {
            say("read home: \(error)")
            try? await control.open("dev.alara.phoneuse")
        }
        say("done")
    }

    static func probe() async {
        await MainActor.run { KeepAwake.shared.setOn(true) }
        DaemonAutomation.logExceptions { say("probe " + $0) }
        do {
            let session = try await PhoneControl.shared.start()
            for line in await PhoneControl.shared.log where !line.hasPrefix("frameworks") { say("probe log: " + line) }
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    DaemonAutomation.probeSnapshot(session, pid: getpid()) { say("probe " + $0) }
                    continuation.resume()
                }
            }
        } catch {
            say("probe: \(error)")
        }
        say("done")
    }

    /// Runs the agent with the scripted brain on `PHONEUSE_AGENT_GOAL`, which by default stays
    /// in this app and the home screen page.
    static func agent() async {
        await MainActor.run { KeepAwake.shared.setOn(true) }
        let goal = ProcessInfo.processInfo.environment["PHONEUSE_AGENT_GOAL"]
            ?? "go home then open Claude Phone then scroll down then scroll up then tap Try the card"
        say("agent goal: \(goal)")
        say("agent developer disk mounted: \(PhoneControl.developerDiskMounted), a path that is not there reads as there: \(FileManager.default.fileExists(atPath: "/System/Developer/Library/Frameworks/NoSuch.framework/NoSuch"))")
        let started = Date()
        let kind = ProcessInfo.processInfo.environment["PHONEUSE_AGENT_BRAIN"]
        let brain: AgentBrain
        switch kind {
        case "model": brain = ModelBrain(log: { say("agent " + $0) })
        case "plan": brain = PlanBrain(log: { say("agent " + $0) })
        default: brain = ScriptedBrain()
        }
        let only: Set<String> = [Bundle.main.bundleIdentifier ?? "dev.alara.phoneuse", ScriptedBrain.springBoard]
        let steps = await Agent(maxSteps: 12, onlyApps: only).run(goal: goal, brain: brain) { step in
            let timing = String(format: " [read %.2f s, act %.2f s]", step.readSeconds, step.actSeconds)
            say("agent on \(step.screen.bundleID) (\(step.screen.visible.count) shown): \(step.action)" + timing + (step.error.map { ", failed: \($0)" } ?? ""))
        }
        for line in await PhoneControl.shared.log where line.hasPrefix("read pid") || line.hasPrefix("accessibility") { say("agent " + line) }
        say("agent finished in \(String(format: "%.1f", Date().timeIntervalSince(started))) s with \(steps.count) steps: \(steps.last?.action.description ?? "nothing")")
        say("done")
    }

    /// Presses Home and saves a screenshot of the home screen as home-shot.png.
    static func homeShot() async {
        await MainActor.run { KeepAwake.shared.setOn(true) }
        do {
            try await PhoneControl.shared.press(1)
            try? await Task.sleep(for: .seconds(1.5))
            if let swipe = ProcessInfo.processInfo.environment["PHONEUSE_HOMESHOT_SWIPE"] {
                let size = await MainActor.run { UIScreen.main.bounds.size }
                let left = CGPoint(x: size.width * 0.15, y: size.height * 0.5), right = CGPoint(x: size.width * 0.85, y: size.height * 0.5)
                try await PhoneControl.shared.swipe(from: swipe == "right" ? left : right, to: swipe == "right" ? right : left)
                try? await Task.sleep(for: .seconds(1.5))
            }
            let png = try await PhoneControl.shared.screenshot()
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try png.write(to: docs.appendingPathComponent("home-shot.png"))
            say("home shot: \(png.count) bytes")
        } catch {
            say("home shot: \(error)")
        }
        say("done")
    }

    /// Hands the app a "Do it" request the way the card does, from `PHONEUSE_DOIT_QUESTION` and
    /// `PHONEUSE_DOIT_ANSWER`, and waits for the app to carry it out. The run stays in this app
    /// and the home screen.
    static func doIt() async {
        let env = ProcessInfo.processInfo.environment
        // PHONEUSE_DOIT_STEPS stands in for the steps Claude writes in the card, separated by "|".
        let steps = env["PHONEUSE_DOIT_STEPS"].map { $0.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
        let request = DoIt.Request(question: env["PHONEUSE_DOIT_QUESTION"] ?? "Go to the home screen", answer: env["PHONEUSE_DOIT_ANSWER"] ?? "", created: Date(), steps: steps)
        // PHONEUSE_DOIT_APPS adds apps, by bundle ID and comma separated, that the run may work in.
        let extra = (env["PHONEUSE_DOIT_APPS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let only = Set([Bundle.main.bundleIdentifier ?? "dev.alara.phoneuse", ScriptedBrain.springBoard] + extra)
        let show = env["PHONEUSE_DOIT_SHOW"] == "1"
        await MainActor.run {
            DoItRunner.shared.onlyApps = only
            DoItRunner.shared.showScreens = show
        }
        // The app coming forward at launch would read as the card opening it, so the request
        // goes in once the launch has settled.
        try? await Task.sleep(for: .seconds(2))
        say("do it: put with status \(DoIt.put(request))")
        DoIt.post(DoIt.waiting)
        try? await Task.sleep(for: .seconds(1))
        for _ in 0..<120 {
            if await MainActor.run(body: { !DoItRunner.shared.isRunning }) { break }
            try? await Task.sleep(for: .seconds(1))
        }
        say("done")
    }

    /// Opens the session in the foreground, goes home, then opens it again from the background
    /// and reads the home screen, the way a "Do it" request finds the app after it was suspended.
    static func backgroundSession() async {
        await MainActor.run { KeepAwake.shared.setOn(true) }
        let control = PhoneControl.shared
        do {
            let first = try await control.readScreen()
            say("background session: read \(first.bundleID) in the foreground, \(first.elements.count) elements")
            try await control.press(1)
            try? await Task.sleep(for: .seconds(3))
            let state = await MainActor.run { UIApplication.shared.applicationState == .background ? "background" : "not background" }
            await control.reset()
            let started = Date()
            let second = try await control.readScreen(only: [ScriptedBrain.springBoard])
            say("background session: opened again in the \(state) and read \(second.bundleID) in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        } catch {
            say("background session: \(error)")
        }
        for line in await control.log where line.contains("uthoriz") || line.contains("Automation") { say("background session: " + line) }
        try? await control.open(Bundle.main.bundleIdentifier ?? "dev.alara.phoneuse")
        say("done")
    }

    /// Asks the phone's Automation Mode reader whether the mode is on and whether turning it on
    /// needs Face ID. It only reads.
    static func automationState() {
        let opened = dlopen("/System/Library/PrivateFrameworks/AutomationMode.framework/AutomationMode", RTLD_NOW) != nil
        guard let type = NSClassFromString("XAMObserver") as? NSObject.Type,
            let observer = type.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
        else {
            say("automation state: no XAMObserver, framework opened \(opened)")
            say("done")
            return
        }
        let on = observer.value(forKey: "automationModeEnabled") as? Bool
        let needsAuth = observer.value(forKey: "automationModeRequiresAuthentication") as? Bool
        say("automation state: on \(on.map(String.init) ?? "?"), needs Face ID to turn on \(needsAuth.map(String.init) ?? "?")")
        say("done")
    }

    /// Turns Automation Mode off and on again around a screen read, timing each part and noting
    /// whether turning it on brings up the Face ID prompt.
    static func automationOffOn() async {
        await MainActor.run { KeepAwake.shared.setOn(true) }
        let control = PhoneControl.shared
        do {
            let first = try await control.readScreen()
            say("off and on: read \(first.bundleID) with the mode on")
            await control.stop(check: true)
            try? await Task.sleep(for: .seconds(2))
            let started = Date()
            let second = try await control.readScreen()
            say("off and on: read \(second.bundleID) in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            await control.stop(check: true)
            say("off and on: closed again at the end")
        } catch {
            say("off and on: \(error)")
        }
        for line in await control.log where line.contains("uthoriz") || line.contains("Automation") || line.contains("session") { say("off and on: " + line) }
        say("done")
    }

    static func run() async {
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "amoff" {
            await automationOffOn()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "amstate" {
            automationState()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "background" {
            await backgroundSession()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "doit" {
            await doIt()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "homeshot" {
            await homeShot()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "agent" {
            await agent()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "probe" {
            await probe()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "read" {
            await read()
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "lockdown" {
            lockdown()
            say("done")
            return
        }
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "automation" {
            await automation()
            return
        }
        let all = addresses()
        if ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST_ONLY"] == "cross" {
            say("addresses: " + all.map { "\($0.interface) \($0.host)" }.joined(separator: "; "))
            await crossInterface(all)
            say("done")
            return
        }
        say("addresses: " + all.map { "\($0.interface) \($0.host)" }.joined(separator: "; "))
        let found = await Bonjour.browse(Bonjour.remotePairing, seconds: 3)
        say("bonjour: " + found.map(\.description).joined(separator: "; "))
        var ports: Set<UInt16> = [49152]
        for candidate in found {
            if let socket = try? await SocketStream.connect(endpoint: candidate.endpoint, timeout: 3) {
                if let remote = socket.remoteHostAndPort { ports.insert(remote.port); say("bonjour resolves to \(remote.host) port \(remote.port)") }
                socket.close()
            }
        }
        for (interface, host) in all {
            for port in ports.sorted() {
                say("\(interface) \(host) port \(port) idle: \(await idle(host, port))")
                say("\(interface) \(host) port \(port) \(await handshake(host, port))")
            }
            say("\(interface) \(host) port \(RSDClient.port) \(await rsd(host))")
        }
        say("done")
    }
}
