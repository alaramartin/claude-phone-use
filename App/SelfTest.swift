import Foundation
import Link
import Network
import UIKit

/// Connection experiments against the phone's own developer services, run at launch when the
/// app is started with `PHONEUSE_SELFTEST=1`. Each line goes to lab.log with the prefix `selftest`.
enum SelfTest {
    static func runIfAsked() {
        guard ProcessInfo.processInfo.environment["PHONEUSE_SELFTEST"] == "1" else { return }
        Task.detached { await run() }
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

    static func run() async {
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
