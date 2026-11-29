import Darwin
import Foundation
import Link
import Network
import Security
import SwiftUI
import UIKit

/// Opens a tunnel to this iPhone's own developer services with the pair record from
/// `linktool pair-usb`, lists the services RSD offers inside it, and runs one test at a time
/// through them: a screenshot, taps, typing, the home button and the accessibility tree.
struct PhoneLinkScreen: View {
    @State private var link = PhoneLink.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 24) {
                Button("Connect") { link.connect() }
                    .disabled(link.isBusy || link.isConnected)
                Button("Disconnect") { link.disconnect() }
                    .disabled(!link.isConnected && !link.isBusy)
            }

            Text(link.recordStatus)

            Toggle("Stay awake in background", isOn: Binding(get: { link.stayAwake }, set: { link.stayAwake = $0 }))
                .fixedSize()

            if link.isReady {
                tests
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(link.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.98, green: 0.976, blue: 0.96).ignoresSafeArea())
        .onAppear { link.loadRecord() }
    }

    private var tests: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 24) {
                Button("Screenshot") { link.test(.screenshot) }
                Button("Home button") { link.test(.home) }
                Button("Accessibility tree") { link.test(.accessibilityTree) }
            }
            HStack(spacing: 24) {
                Button("Tap test in 5 s") { link.test(.tap(stream: false)) }
                Button("Tap test with stream in 5 s") { link.test(.tap(stream: true)) }
            }
            Button("Type test in 5 s") { link.test(.type) }
            if let shot = link.lastShot {
                Image(uiImage: shot)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 160)
            }
        }
        .disabled(link.isTesting)
    }
}

@MainActor
@Observable
final class PhoneLink {
    static let shared = PhoneLink()

    enum Test {
        case screenshot
        case tap(stream: Bool)
        case type
        case home
        case accessibilityTree
    }

    private(set) var lines: [String] = []
    private(set) var recordStatus = "Pair record: checking"
    private(set) var isBusy = false
    private(set) var isConnected = false
    private(set) var isTesting = false
    private(set) var lastShot: UIImage?
    var stayAwake = true {
        didSet { KeepAwake.shared.setOn(stayAwake && (isConnected || isTesting)) }
    }

    var isReady: Bool { rsd != nil }

    private var record: PairRecord?
    private var task: Task<Void, Never>?
    private var control: SocketStream?
    private var tunnelSocket: SocketStream?
    private var tunnel: Tunnel?
    private var rsd: RSDSession?
    private var started = Date()

    func loadRecord() {
        let file = PairRecordStore.importFile
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file)
                let parsed = try PairRecord(plist: data)
                try PairRecordStore.save(data)
                guard let stored = try PairRecordStore.load(), try PairRecord(plist: stored) == parsed else {
                    throw PairRecordStore.Failure.readBackDiffers
                }
                try FileManager.default.removeItem(at: file)
                say("imported \(file.lastPathComponent) into the keychain and deleted the file")
            } catch {
                say("import of \(file.lastPathComponent) failed: \(describe(error))")
            }
        }
        do {
            if let data = try PairRecordStore.load() {
                let loaded = try PairRecord(plist: data)
                record = loaded
                recordStatus = "Pair record: present (host \(loaded.hostIdentifier), device \(loaded.deviceIdentifier ?? "unknown"))"
            } else {
                record = nil
                recordStatus = "Pair record: missing"
            }
        } catch {
            record = nil
            recordStatus = "Pair record: unreadable (\(describe(error)))"
        }
        Lab.log("link \(recordStatus)")
    }

    func connect() {
        guard !isBusy else { return }
        isBusy = true
        started = Date()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run()
            } catch is CancellationError {
                self.step("stopped")
            } catch {
                self.step("failed: \(self.describe(error))")
                self.closeEverything()
            }
            self.isBusy = false
        }
    }

    func disconnect() {
        task?.cancel()
        task = nil
        closeEverything()
        isBusy = false
        say("disconnected")
    }

    private func run() async throws {
        step("connect")
        guard let record else { throw LinkStepError.noRecord }

        step("browsing \(Bonjour.remotePairing)")
        let found = await Bonjour.browse(Bonjour.remotePairing, seconds: 3)
        step("found \(found.count): \(found.map(\.description).joined(separator: "; "))")
        try Task.checkCancellation()

        let local = LocalAddresses.current()
        step("this phone's addresses: \(local.sorted().joined(separator: ", "))")
        var ownService: (host: String, port: UInt16)?
        for candidate in found {
            do {
                let socket = try await SocketStream.connect(endpoint: candidate.endpoint, timeout: 5)
                let remote = socket.remoteHostAndPort
                socket.close()
                guard let remote else {
                    step("\(candidate.name): connected, no remote address")
                    continue
                }
                if local.contains(LocalAddresses.normalized(remote.host)) {
                    step("\(candidate.name) on \(candidate.interfaces.joined(separator: ",")) is this phone at \(remote.host) port \(remote.port)")
                    ownService = (remote.host, remote.port)
                    break
                }
                step("\(candidate.name) is another device at \(remote.host) port \(remote.port)")
            } catch {
                step("\(candidate.name): \(describe(error))")
            }
        }
        guard let ownService else { throw LinkStepError.ownServiceNotFound(found.count) }
        try Task.checkCancellation()

        var hosts = LocalAddresses.wifiIPv4() + ["127.0.0.1", "::1", ownService.host]
        var seen = Set<String>()
        hosts = hosts.filter { seen.insert($0).inserted }
        var reached: (socket: SocketStream, channel: ControlChannel, handshake: HandshakeReply)?
        for host in hosts {
            do {
                let socket = try await SocketStream.connect(host: host, port: ownService.port, timeout: 5)
                let channel = ControlChannel(transport: FramedTransport(socket))
                do {
                    let handshake = try await withTimeout(5, "handshake") { try await channel.handshake() }
                    step("handshake at \(host) port \(ownService.port) worked")
                    reached = (socket, channel, handshake)
                    break
                } catch {
                    socket.close()
                    throw error
                }
            } catch {
                step("\(host) port \(ownService.port): \(describe(error))")
            }
        }
        guard let reached else { throw LinkStepError.ownServiceNotFound(found.count) }
        let chosen = (socket: reached.socket, port: ownService.port)
        control = chosen.socket
        let channel = reached.channel
        let handshake = reached.handshake
        try Task.checkCancellation()

        step("handshake: \(handshake.raw)")

        let session = try await withTimeout(15, "pair-verify") {
            try await PairVerify.run(channel, record: record) { line in
                Task { @MainActor in self.step("pair-verify: \(line)") }
            }
        }
        let signature = session.deviceSignatureValid.map { $0 ? "valid" : "invalid" } ?? "not checked"
        step("pair-verify done, device \(session.deviceIdentifier ?? "unknown"), device signature \(signature)")

        let listener = try await withTimeout(10, "createListener") {
            try await channel.createTCPListener(psk: session.sharedSecret)
        }
        step("listener on port \(listener.port): \(listener.raw)")

        guard case .hostPort(let remoteHost, _) = chosen.socket.connection.currentPath?.remoteEndpoint,
              let listenerPort = NWEndpoint.Port(rawValue: listener.port)
        else { throw LinkStepError.noRemoteAddress }
        let socket = try await SocketStream.connect(endpoint: .hostPort(host: remoteHost, port: listenerPort))
        tunnelSocket = socket
        step("connected to the listener at \(remoteHost) port \(listener.port)")

        let tls = try await withTimeout(10, "TLS") {
            try await TLSPSKStream.connect(over: socket, psk: session.sharedSecret)
        }
        step(String(format: "TLS up, suite 0x%04X", tls.suite.rawValue))

        let opened = try await withTimeout(10, "tunnel handshake") { try await Tunnel.open(over: tls) }
        tunnel = opened
        opened.log = { line in Task { @MainActor in self.step("tunnel: \(line)") } }
        let parameters = opened.parameters
        step("tunnel up: client \(parameters.clientAddress) netmask \(parameters.netmask) mtu \(parameters.mtu), server \(parameters.serverAddress), RSD port \(parameters.serverRSDPort)")
        step("tunnel parameters: \(parameters.raw)")
        isConnected = true
        KeepAwake.shared.setOn(stayAwake)

        let rsdStream = try await opened.connectRSD()
        step("TCP to RSD at [\(parameters.serverAddress)]:\(parameters.serverRSDPort) connected")
        let rsdSession = try await RSDClient.connect(on: rsdStream)
        let info = rsdSession.info
        step("RSD: \(info.services.count) services, device \(info.uuid?.uuidString ?? "unknown"), messaging protocol \(info.messagingProtocolVersion.map(String.init) ?? "?")")
        for service in info.services.sorted(by: { $0.name < $1.name }) {
            step("  \(service.name) port \(service.port)")
        }
        rsd = rsdSession
        step("listing done, tunnel and RSD stay open until Disconnect")
    }

    private func closeEverything() {
        if let rsd {
            Task { await rsd.close() }
        }
        rsd = nil
        tunnel?.close()
        tunnel = nil
        tunnelSocket?.close()
        tunnelSocket = nil
        control?.close()
        control = nil
        isConnected = false
        KeepAwake.shared.setOn(false)
    }

    // MARK: Tests

    func test(_ test: Test) {
        guard !isTesting, let rsd, let tunnel else { return }
        isTesting = true
        started = Date()
        Task {
            await KeepAwake.shared.whileRunning("phone link test") {
                do {
                    try await self.run(test, rsd: rsd, tunnel: tunnel)
                } catch {
                    self.step("failed: \(self.describe(error))")
                }
            }
            self.isTesting = false
        }
    }

    private func run(_ test: Test, rsd: RSDSession, tunnel: Tunnel) async throws {
        let device = tunnel.parameters.serverAddress
        let net = tunnel.net
        let dial: DeviceDialer = { port in try await net.connect(to: device, port: port) }
        let log: (String) -> Void = { line in Task { @MainActor in self.step("  \(line)") } }
        switch test {
        case .screenshot:
            step("screenshot: connecting to \(ScreenCaptureService.serviceName)")
            let connection = try await DeviceService.connect(named: ScreenCaptureService.serviceName, in: rsd.info, dial: dial, log: log)
            defer { Task { await connection.close() } }
            let shot = try await ScreenCaptureService(connection: connection).capture()
            step("screenshot: \(shot.image.count) bytes, format \(shot.format ?? "unknown"), display \(shot.displayUniqueID ?? "primary")")
            let folder = Self.documents.appendingPathComponent("link-shots")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).png")
            try shot.image.write(to: file)
            lastShot = UIImage(data: shot.image)
            step("screenshot: saved \(file.lastPathComponent), \(lastShot.map { "\(Int($0.size.width))x\(Int($0.size.height)) at scale \($0.scale)" } ?? "not an image UIKit can read")")

        case .tap(let stream):
            try await countdown("tap\(stream ? " with stream" : "")")
            step("tap: opening the touch session\(stream ? " with the screen stream" : "")")
            let touch = try await TouchSession.open(session: rsd, tunnel: tunnel, device: device, withStream: stream, log: log)
            step("tap: session open on \(touch.route.rawValue)")
            do {
                try await touch.tap(x: 0.5, y: 0.5)
                step("tap: sent at the centre of the screen")
                if let counts = await touch.streamCounts() { step("tap: stream \(counts)") }
            } catch {
                await touch.close()
                throw error
            }
            await touch.close()
            step("tap: session closed")

        case .type:
            try await countdown("type")
            step("type: opening the touch session with the screen stream")
            let touch = try await TouchSession.open(session: rsd, tunnel: tunnel, device: device, withStream: true, log: log)
            do {
                let untypeable = try await touch.type("hello")
                step("type: sent \"hello\"\(untypeable.isEmpty ? "" : ", no key for \(untypeable)")")
                if let counts = await touch.streamCounts() { step("type: stream \(counts)") }
            } catch {
                await touch.close()
                throw error
            }
            await touch.close()
            step("type: session closed")

        case .home:
            step("home: connecting to \(IndigoHIDService.serviceName)")
            let connection = try await DeviceService.connect(named: IndigoHIDService.serviceName, in: rsd.info, dial: dial, log: log)
            defer { Task { await connection.close() } }
            try await IndigoHIDService(connection: connection).press(.home)
            step("home: pressed")

        case .accessibilityTree:
            guard let service = rsd.info.service(AXRemoteService.serviceName) else {
                throw CoreDeviceError.serviceNotListed(AXRemoteService.serviceName)
            }
            step("accessibility: opening \(service.name) on port \(service.port)")
            let (ax, version) = try await AXTranslatorClient.open(service, dial: dial, log: log)
            step("accessibility: device API version \(version.map { "\($0)" } ?? "none")")
            do {
                guard let root = try await ax.frontmostApplication() else {
                    step("accessibility: no frontmost application element")
                    await ax.close()
                    return
                }
                let elements = try await ax.tree(from: root, maxElements: 200)
                var text = ""
                for element in elements {
                    let line = Self.describe(element)
                    text += line + "\n"
                    Lab.log("link ax \(line)")
                }
                let file = Self.documents.appendingPathComponent("link-ax.txt")
                try text.write(to: file, atomically: true, encoding: .utf8)
                step("accessibility: \(elements.count) elements written to \(file.lastPathComponent)")
                for line in text.split(separator: "\n").prefix(40) { say(String(line)) }
            } catch {
                await ax.close()
                throw error
            }
            await ax.close()
        }
    }

    private func countdown(_ name: String) async throws {
        for second in stride(from: 5, to: 0, by: -1) {
            step("\(name) in \(second)")
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func describe(_ element: AXTranslatorClient.Element) -> String {
        let indent = String(repeating: "  ", count: element.depth)
        let frame = element.frame.map {
            $0.isNull ? "no frame" : String(format: "(%.0f,%.0f %.0fx%.0f)", $0.minX, $0.minY, $0.width, $0.height)
        } ?? "-"
        let words = [element.label, element.descriptionText, element.value, element.identifier.map { "#" + $0 }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return "\(indent)role \(element.role.map(String.init) ?? "-")  \(frame)  \(words.joined(separator: " | "))"
    }

    private func step(_ message: String) {
        say(String(format: "%7.3fs %@", Date().timeIntervalSince(started), message))
    }

    private func say(_ message: String) {
        lines.append(message)
        Lab.log("link \(message)")
    }

    private func describe(_ error: Error) -> String {
        "\(type(of: error)): \(error)"
    }
}

enum LinkStepError: Error, CustomStringConvertible {
    case noRecord
    case ownServiceNotFound(Int)
    case noRemoteAddress

    var description: String {
        switch self {
        case .noRecord:
            return "there is no pair record. Pair over USB with linktool pair-usb and copy the record to Documents/phone-link.plist"
        case .ownServiceNotFound(let count):
            return "none of the \(count) remote pairing services found is this phone"
        case .noRemoteAddress:
            return "the control connection has no remote address to open the listener on"
        }
    }
}

/// The pair record, kept as a generic password that only this app can read.
enum PairRecordStore {
    static let service = "dev.alara.phoneuse.link"
    static let account = "pair-record"

    static var importFile: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("phone-link.plist")
    }

    enum Failure: Error, CustomStringConvertible {
        case keychain(String, OSStatus)
        case readBackDiffers

        var description: String {
            switch self {
            case .keychain(let what, let status):
                let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
                return "keychain \(what) returned \(status) (\(message))"
            case .readBackDiffers:
                return "the record read back from the keychain differs from the file"
            }
        }
    }

    /// The app's own access group, `<team prefix>dev.alara.phoneuse`. The team prefix comes from
    /// the shared group in Info.plist.
    private static var appGroup: String? {
        let sharedSuffix = "dev.alara.phoneuse.shared"
        guard let shared = SharedKeychain.group, shared.hasSuffix(sharedSuffix), !shared.contains("$(") else { return nil }
        return String(shared.dropLast(sharedSuffix.count)) + "dev.alara.phoneuse"
    }

    private static func query() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let appGroup { query[kSecAttrAccessGroup as String] = appGroup }
        return query
    }

    static func save(_ data: Data) throws {
        let deleted = SecItemDelete(query() as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failure.keychain("delete", deleted) }
        var add = query()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain("add", status) }
    }

    static func load() throws -> Data? {
        var read = query()
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain("read", status) }
        return result as? Data
    }
}

/// The IP addresses on this device's own interfaces, without scope suffixes.
enum LocalAddresses {
    static func current() -> Set<String> {
        var addresses = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return addresses }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.insert(normalized(String(cString: host)))
            }
        }
        return addresses
    }

    /// IPv4 addresses on the Wi-Fi and wired interfaces, leaving out link-local ones.
    static func wifiIPv4() -> [String] {
        var addresses: [(interface: String, host: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(cString: host)
                if !text.hasPrefix("169.254.") { addresses.append((name, text)) }
            }
        }
        return addresses.sorted { ($0.interface == "en0" ? 0 : 1, $0.interface) < ($1.interface == "en0" ? 0 : 1, $1.interface) }.map(\.host)
    }

    static func normalized(_ host: String) -> String {
        let bare = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        return bare.lowercased()
    }
}
