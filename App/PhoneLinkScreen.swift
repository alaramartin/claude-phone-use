import Darwin
import Foundation
import Link
import Network
import Security
import SwiftUI

/// Opens a tunnel to this iPhone's own developer services with the pair record from
/// `linktool pair-usb`, then lists the services RSD offers inside it.
struct PhoneLinkScreen: View {
    @State private var link = PhoneLink()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 24) {
                Button("Connect") { link.connect() }
                    .disabled(link.isBusy || link.isConnected)
                Button("Disconnect") { link.disconnect() }
                    .disabled(!link.isConnected && !link.isBusy)
            }

            Text(link.recordStatus)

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
}

@MainActor
@Observable
final class PhoneLink {
    private(set) var lines: [String] = []
    private(set) var recordStatus = "Pair record: checking"
    private(set) var isBusy = false
    private(set) var isConnected = false

    private var record: PairRecord?
    private var task: Task<Void, Never>?
    private var control: SocketStream?
    private var tunnelSocket: SocketStream?
    private var tunnel: Tunnel?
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
        var chosen: (socket: SocketStream, host: String, port: UInt16)?
        for candidate in found {
            do {
                let socket = try await SocketStream.connect(endpoint: candidate.endpoint, timeout: 5)
                guard let remote = socket.remoteHostAndPort else {
                    step("\(candidate.name): connected, no remote address")
                    socket.close()
                    continue
                }
                if local.contains(LocalAddresses.normalized(remote.host)) {
                    step("\(candidate.name) on \(candidate.interfaces.joined(separator: ",")) is this phone at \(remote.host) port \(remote.port)")
                    chosen = (socket, remote.host, remote.port)
                    break
                }
                step("\(candidate.name) is another device at \(remote.host) port \(remote.port)")
                socket.close()
            } catch {
                step("\(candidate.name): \(describe(error))")
            }
        }
        guard let chosen else { throw LinkStepError.ownServiceNotFound(found.count) }
        control = chosen.socket
        try Task.checkCancellation()

        let channel = ControlChannel(transport: FramedTransport(chosen.socket))
        let handshake = try await withTimeout(10, "handshake") { try await channel.handshake() }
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

        let rsdStream = try await opened.connectRSD()
        step("TCP to RSD at [\(parameters.serverAddress)]:\(parameters.serverRSDPort) connected")
        let info = try await RSDClient.discover(on: rsdStream)
        step("RSD: \(info.services.count) services, device \(info.uuid?.uuidString ?? "unknown"), messaging protocol \(info.messagingProtocolVersion.map(String.init) ?? "?")")
        for service in info.services.sorted(by: { $0.name < $1.name }) {
            step("  \(service.name) port \(service.port)")
        }
        step("listing done, tunnel stays up until Disconnect")
    }

    private func closeEverything() {
        tunnel?.close()
        tunnel = nil
        tunnelSocket?.close()
        tunnelSocket = nil
        control?.close()
        control = nil
        isConnected = false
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

    static func normalized(_ host: String) -> String {
        let bare = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        return bare.lowercased()
    }
}
