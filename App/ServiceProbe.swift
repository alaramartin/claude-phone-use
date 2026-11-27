import Darwin
import Foundation
import Network
import Observation

/// Measures which of the phone's own developer services an app on the phone
/// can reach over local paths: every interface address, loopback, Unix
/// sockets and Bonjour. Every connect is read-only; the only bytes sent are
/// one lockdown QueryType request.
@MainActor
@Observable
final class ServiceProbe {
    private(set) var lines: [String] = []
    private(set) var isRunning = false
    private(set) var hasRun = false
    private(set) var localNetworkDenied = false

    func run() {
        guard !isRunning else { return }
        isRunning = true
        localNetworkDenied = false
        lines = []
        let run = ProbeRun { [weak self] line in
            Lab.log("probe \(line)")
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.lines.append(line) }
            }
        }
        Task.detached {
            let denied = await run.start()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    self?.localNetworkDenied = denied
                    self?.isRunning = false
                    self?.hasRun = true
                }
            }
        }
    }
}

final class ProbeRun: @unchecked Sendable {
    static let lockdownPort: UInt16 = 62078
    static let remoteServiceDiscoveryPort: UInt16 = 58783
    static let bonjourTypes = [
        "_remotepairing._tcp",
        "_remotepairing-manual-pairing._tcp",
        "_apple-mobdev2._tcp",
        "_remoted._tcp",
        "_apple-pairable._tcp",
    ]
    static let unixSockets = ["/var/run/lockdown.sock", "/var/run/usbmuxd"]
    static let remotePairingPort: UInt16 = 49152
    static let timeout: TimeInterval = 3

    private let report: @Sendable (String) -> Void
    private let tally = Tally()
    private var localNetworkDenied = false
    private var remotePairingResults: [NWBrowser.Result] = []

    init(report: @escaping @Sendable (String) -> Void) {
        self.report = report
    }

    func start() async -> Bool {
        report("start, \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let addresses = listInterfaces()
        let targets = makeTargets(from: addresses)
        await probeLockdown(targets)
        probeRemoteServiceDiscovery(targets)
        await probeBonjour()
        probeUnixSockets()
        probeLockdownFromOtherSources(targets)
        await probeRemotePairing(targets)
        report("summary: lockdownd opened \(tally["lockdown opened"])/\(tally["lockdown tried"]), "
            + "QueryType answered \(tally["QueryType answered"]); "
            + "RSD opened \(tally["rsd opened"])/\(tally["rsd tried"]); "
            + "bonjour found \(tally["bonjour found"]), opened \(tally["bonjour opened"]); "
            + "lockdownd from another local source opened \(tally["other source opened"])/\(tally["other source tried"]); "
            + "remote pairing handshake answered \(tally["remotepairing answered"])/\(tally["remotepairing opened"]); "
            + "local network \(localNetworkDenied ? "denied" : "not denied")")
        return localNetworkDenied
    }

    // MARK: 1. Interfaces

    private func listInterfaces() -> [LocalAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else {
            report("1 getifaddrs failed: \(Sock.errnoText(errno))")
            return []
        }
        defer { freeifaddrs(head) }

        var addresses: [LocalAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let item = entry.pointee
            cursor = item.ifa_next
            let name = String(cString: item.ifa_name)
            let flags = "flags 0x\(String(item.ifa_flags, radix: 16)) \(Sock.flagNames(item.ifa_flags))"
            guard let raw = item.ifa_addr else {
                report("1 if \(name) no address \(flags)")
                continue
            }
            let family = Int32(raw.pointee.sa_family)
            switch family {
            case AF_INET, AF_INET6:
                let storage = Sock.storage(copying: raw, interface: name)
                let text = Sock.text(storage)
                var line = "1 if \(name) \(family == AF_INET ? "inet" : "inet6") \(text)"
                if let mask = item.ifa_netmask {
                    line += " mask \(Sock.text(Sock.storage(copying: mask, interface: nil)))"
                }
                if item.ifa_flags & UInt32(IFF_POINTOPOINT) != 0, let peer = item.ifa_dstaddr,
                   Int32(peer.pointee.sa_family) == family {
                    line += " peer \(Sock.text(Sock.storage(copying: peer, interface: name)))"
                }
                report("\(line) \(flags)")
                addresses.append(LocalAddress(interface: name, family: family, text: text, storage: storage))
            case AF_LINK:
                report("1 if \(name) link \(Sock.linkText(raw)) \(flags)")
            default:
                report("1 if \(name) family \(family) \(flags)")
            }
        }
        return addresses
    }

    private func makeTargets(from addresses: [LocalAddress]) -> [LocalAddress] {
        var targets: [LocalAddress] = []
        for fixed in ["127.0.0.1", "::1"] {
            if let storage = Sock.storage(numeric: fixed) {
                targets.append(LocalAddress(interface: "lo0", family: Int32(storage.ss_family), text: fixed, storage: storage))
            }
        }
        for address in addresses where !targets.contains(where: { $0.text == address.text }) {
            targets.append(address)
        }
        report("1 \(addresses.count) addresses, \(targets.count) targets")
        return targets
    }

    // MARK: 2. lockdownd

    private func probeLockdown(_ targets: [LocalAddress]) async {
        let bsd = Self.inParallel(targets) { target -> [String] in
            self.tally.add("lockdown tried")
            let address = Sock.with(port: Self.lockdownPort, target.storage)
            let label = "2 lockdownd \(Sock.text(address))"
            let outcome = Sock.connect(to: address, timeout: Self.timeout)
            guard case .connected(let fd, _) = outcome else { return ["\(label): \(outcome.text)"] }
            self.tally.add("lockdown opened")
            let reply = self.queryType(fd)
            close(fd)
            return ["\(label): \(outcome.text)", "\(label) \(reply)"]
        }
        let network = await withTaskGroup(of: (Int, String).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(target.text), port: NWEndpoint.Port(rawValue: Self.lockdownPort)!)
                    return (index, await NetworkProbe.connect(to: endpoint, timeout: Self.timeout))
                }
            }
            var lines = [String](repeating: "", count: targets.count)
            for await (index, line) in group { lines[index] = line }
            return lines
        }
        for (index, target) in targets.enumerated() {
            bsd[index].forEach(report)
            report("2 lockdownd \(Sock.text(Sock.with(port: Self.lockdownPort, target.storage))) via Network.framework: \(network[index])")
        }
    }

    private func queryType(_ fd: Int32) -> String {
        let reply = exchangeQueryType(fd)
        if reply.answered { tally.add("QueryType answered") }
        return reply.text
    }

    private func exchangeQueryType(_ fd: Int32) -> (answered: Bool, text: String) {
        let request: [String: Any] = ["Label": "PhoneUseProbe", "Request": "QueryType"]
        guard let body = try? PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0) else {
            return (false, "QueryType request could not be built")
        }
        var packet = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        packet.append(body)

        let started = Date()
        let deadline = started.addingTimeInterval(Self.timeout)
        if let failure = Sock.sendAll(fd, packet, until: deadline) {
            return (false, "QueryType not sent: \(failure)")
        }
        let header = Sock.receive(fd, count: 4, until: deadline)
        guard header.data.count == 4 else {
            return (false, "QueryType sent (\(packet.count) bytes), no reply header: \(header.end ?? "?") after "
                + "\(Sock.milliseconds(since: started)) ms, got \(header.data.count) bytes \(Sock.hex(header.data))")
        }
        let length = header.data.reduce(0) { $0 << 8 | Int($1) }
        guard length <= 1_000_000 else {
            return (false, "QueryType reply length \(length) too large, header \(Sock.hex(header.data))")
        }
        let reply = Sock.receive(fd, count: length, until: deadline)
        guard reply.data.count == length else {
            return (false, "QueryType reply cut short at \(reply.data.count)/\(length) bytes: \(reply.end ?? "?")")
        }
        let elapsed = Sock.milliseconds(since: started)
        if let plist = try? PropertyListSerialization.propertyList(from: reply.data, format: nil) {
            return (true, "QueryType reply \(length) bytes in \(elapsed) ms: \(Sock.describe(plist))")
        }
        let text = String(data: reply.data, encoding: .utf8) ?? Sock.hex(reply.data.prefix(64))
        return (true, "QueryType reply \(length) bytes in \(elapsed) ms, not a plist: \(text)")
    }

    // MARK: 3. RemoteServiceDiscovery

    private func probeRemoteServiceDiscovery(_ targets: [LocalAddress]) {
        let lines = Self.inParallel(targets) { target -> [String] in
            self.tally.add("rsd tried")
            let address = Sock.with(port: Self.remoteServiceDiscoveryPort, target.storage)
            let label = "3 rsd \(Sock.text(address))"
            let outcome = Sock.connect(to: address, timeout: Self.timeout)
            guard case .connected(let fd, _) = outcome else { return ["\(label): \(outcome.text)"] }
            self.tally.add("rsd opened")
            let first = Sock.receive(fd, count: 64, until: Date().addingTimeInterval(1))
            close(fd)
            let received = first.data.isEmpty ? "nothing received" : "received \(first.data.count) bytes \(Sock.hex(first.data))"
            return ["\(label): \(outcome.text), \(received)\(first.end.map { ", then \($0)" } ?? "")"]
        }
        lines.joined().forEach(report)
    }

    // MARK: 4. Bonjour

    private func probeBonjour() async {
        let queue = DispatchQueue(label: "phoneuse.probe.bonjour")
        let denied = Locked(false)
        let report = self.report
        var browsers: [(type: String, browser: NWBrowser)] = []

        for type in Self.bonjourTypes {
            let parameters = NWParameters()
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: "local."), using: parameters)
            browser.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    report("4 bonjour \(type): browsing")
                case .waiting(let error):
                    if NetworkProbe.isPolicyDenied(error) { denied.set(true) }
                    report("4 bonjour \(type): waiting, \(NetworkProbe.describe(error))")
                case .failed(let error):
                    if NetworkProbe.isPolicyDenied(error) { denied.set(true) }
                    report("4 bonjour \(type): failed, \(NetworkProbe.describe(error))")
                case .setup, .cancelled:
                    break
                @unknown default:
                    report("4 bonjour \(type): state \(state)")
                }
            }
            browser.browseResultsChangedHandler = { _, changes in
                for change in changes {
                    switch change {
                    case .added(let result):
                        report("4 bonjour \(type): found \(NetworkProbe.describe(result))")
                    case .removed(let result):
                        report("4 bonjour \(type): gone \(NetworkProbe.describe(result))")
                    case .changed(old: _, new: let result, flags: let flags):
                        report("4 bonjour \(type): changed \(flags) \(NetworkProbe.describe(result))")
                    case .identical:
                        break
                    @unknown default:
                        break
                    }
                }
            }
            browser.start(queue: queue)
            browsers.append((type, browser))
        }

        try? await Task.sleep(for: .seconds(5))

        let snapshot = browsers
        let found: [(type: String, results: [NWBrowser.Result])] = await withCheckedContinuation { continuation in
            queue.async {
                let results = snapshot.map { ($0.type, Array($0.browser.browseResults)) }
                snapshot.forEach { $0.browser.cancel() }
                continuation.resume(returning: results)
            }
        }
        if denied.get() { localNetworkDenied = true }

        for (type, results) in found {
            report("4 bonjour \(type): \(results.count) after 5 s")
            let outcomes = await withTaskGroup(of: (Int, String).self) { group in
                for (index, result) in results.enumerated() {
                    group.addTask {
                        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
                        parameters.includePeerToPeer = true
                        return (index, await NetworkProbe.connect(to: result.endpoint, parameters: parameters, timeout: Self.timeout))
                    }
                }
                var lines = [String](repeating: "", count: results.count)
                for await (index, line) in group { lines[index] = line }
                return lines
            }
            for (result, outcome) in zip(results, outcomes) {
                tally.add("bonjour found")
                if outcome.hasPrefix("connected") { tally.add("bonjour opened") }
                report("4 bonjour \(type) connect \(result.endpoint): \(outcome)")
            }
            if type == "_remotepairing._tcp" { remotePairingResults = results }
        }
    }

    // MARK: 5. Other local routes

    private func probeUnixSockets() {
        for path in Self.unixSockets {
            var info = stat()
            if stat(path, &info) == 0 {
                let kind = (info.st_mode & S_IFMT) == S_IFSOCK ? "socket" : "not a socket"
                report("5 unix \(path): exists, \(kind), mode 0o\(String(info.st_mode & 0o7777, radix: 8)), uid \(info.st_uid)")
            } else {
                report("5 unix \(path): stat \(Sock.errnoText(errno))")
            }
            guard let address = Sock.storage(unixPath: path) else { continue }
            let outcome = Sock.connect(to: address, timeout: Self.timeout)
            report("5 unix \(path) connect: \(outcome.text)")
            if case .connected(let fd, _) = outcome {
                if path == "/var/run/lockdown.sock" {
                    report("5 unix \(path) \(queryType(fd))")
                }
                close(fd)
            }
        }
    }

    private func probeLockdownFromOtherSources(_ targets: [LocalAddress]) {
        let pairs = targets.flatMap { target in
            targets.filter { $0.family == target.family && $0.text != target.text }.map { (source: $0, target: target) }
        }
        let lines = Self.inParallel(pairs) { pair -> [String] in
            self.tally.add("other source tried")
            let destination = Sock.with(port: Self.lockdownPort, pair.target.storage)
            let label = "5 lockdownd from \(pair.source.text) to \(Sock.text(destination))"
            let outcome = Sock.connect(to: destination, from: pair.source.storage, timeout: Self.timeout)
            guard case .connected(let fd, _) = outcome else { return ["\(label): \(outcome.text)"] }
            self.tally.add("other source opened")
            let reply = self.queryType(fd)
            close(fd)
            return ["\(label): \(outcome.text)", "\(label) \(reply)"]
        }
        lines.joined().forEach(report)
    }

    // MARK: 6. Remote pairing handshake

    private func probeRemotePairing(_ targets: [LocalAddress]) async {
        report("6 remotepairing: \(remotePairingResults.count) bonjour result(s), handshake wireProtocolVersion \(RemotePairing.wireProtocolVersion)")
        var ports: Set<UInt16> = [Self.remotePairingPort]
        for result in remotePairingResults {
            let spoken = await speakOverBonjour(result)
            spoken.lines.forEach(report)
            if let port = spoken.port { ports.insert(port) }
        }
        let explicit = targets.filter { $0.interface == "lo0" || $0.interface == "en0" }
        let combos = explicit.flatMap { target in ports.sorted().map { (target, $0) } }
        if combos.isEmpty {
            report("6 remotepairing: no loopback or en0 address to try")
            return
        }
        let lines = Self.inParallel(combos) { self.speakOverSocket($0.0, port: $0.1) }
        lines.joined().forEach(report)
    }

    /// Speaks the handshake over a Bonjour-resolved endpoint, whatever address
    /// and port it resolves to. Returns the resolved port so the socket path
    /// can try it too.
    private func speakOverBonjour(_ result: NWBrowser.Result) async -> (lines: [String], port: UInt16?) {
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = true
        let connection = FramedConnection(to: result.endpoint, using: parameters)
        let opening = "6 remotepairing bonjour \(result.endpoint)"
        if let error = await connection.ready(timeout: Self.timeout) {
            connection.cancel()
            return (["\(opening): \(error)"], nil)
        }
        tally.add("remotepairing opened")
        let label = "6 remotepairing \(connection.resolvedRemote) on \(connection.resolvedInterfaces)"
        var lines = ["\(opening): connected, resolved \(connection.resolvedRemote) on \(connection.resolvedInterfaces)"]
        let port = connection.resolvedPort
        if let error = await connection.send(RemotePairing.handshakeFrame()) {
            connection.cancel()
            lines.append("\(label) handshake not sent: \(error)")
            return (lines, port)
        }
        let reply = await connection.readFrame(until: Date().addingTimeInterval(Self.timeout))
        guard let body = reply.body else {
            connection.cancel()
            lines.append("\(label) \(reply.note)")
            return (lines, port)
        }
        tally.add("remotepairing answered")
        lines.append("\(label) \(reply.note)")
        lines.append(contentsOf: RemotePairing.describe(label: label, body: body))
        let follow = await connection.readFrame(until: Date().addingTimeInterval(Self.timeout))
        lines.append(contentsOf: Self.followUpLines(label: label, frame: follow))
        connection.cancel()
        return (lines, port)
    }

    private func speakOverSocket(_ target: LocalAddress, port: UInt16) -> [String] {
        let address = Sock.with(port: port, target.storage)
        let label = "6 remotepairing \(Sock.text(address))"
        let outcome = Sock.connect(to: address, timeout: Self.timeout)
        guard case .connected(let fd, let text) = outcome else { return ["\(label): \(outcome.text)"] }
        defer { close(fd) }
        tally.add("remotepairing opened")
        var lines = ["\(label): \(text)"]
        if let failure = Sock.sendAll(fd, RemotePairing.handshakeFrame(), until: Date().addingTimeInterval(Self.timeout)) {
            lines.append("\(label) handshake not sent: \(failure)")
            return lines
        }
        let reply = RemotePairing.readFrame(fd, until: Date().addingTimeInterval(Self.timeout))
        guard let body = reply.body else {
            lines.append("\(label) \(reply.note)")
            return lines
        }
        tally.add("remotepairing answered")
        lines.append("\(label) \(reply.note)")
        lines.append(contentsOf: RemotePairing.describe(label: label, body: body))
        let follow = RemotePairing.readFrame(fd, until: Date().addingTimeInterval(Self.timeout))
        lines.append(contentsOf: Self.followUpLines(label: label, frame: follow))
        return lines
    }

    private static func followUpLines(label: String, frame: (body: Data?, note: String)) -> [String] {
        guard let body = frame.body else {
            return ["\(label) no follow-up within \(Int(timeout)) s: \(frame.note)"]
        }
        return ["\(label) follow-up \(frame.note)"] + RemotePairing.describe(label: "\(label) follow-up", body: body)
    }

    /// Runs blocking socket work on up to 32 threads at once, so addresses
    /// that time out don't hold up the rest, and returns the results in the
    /// items' order.
    private static func inParallel<Item>(_ items: [Item], _ body: @escaping (Item) -> [String]) -> [[String]] {
        let results = Locked([[String]](repeating: [], count: items.count))
        let group = DispatchGroup()
        let slots = DispatchSemaphore(value: 32)
        for (index, item) in items.enumerated() {
            slots.wait()
            group.enter()
            Thread {
                let lines = body(item)
                results.update { $0[index] = lines }
                slots.signal()
                group.leave()
            }.start()
        }
        group.wait()
        return results.get()
    }
}

struct LocalAddress {
    let interface: String
    let family: Int32
    let text: String
    let storage: sockaddr_storage
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
    func update<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
}

final class Tally: @unchecked Sendable {
    private let counts = Locked([String: Int]())

    func add(_ key: String) { counts.update { $0[key, default: 0] += 1 } }
    subscript(key: String) -> Int { counts.get()[key, default: 0] }
}

/// The CoreDevice remote pairing protocol as a client speaks it on the
/// `_remotepairing._tcp` TCP stream: a nine-byte `RPPairing` magic, a
/// big-endian 16-bit body length, then that many bytes of UTF-8 JSON. The
/// only message built here is the opening handshake an unpaired host sends;
/// it does not start pair-setup or pair-verify and shows no prompt.
enum RemotePairing {
    static let magic: [UInt8] = Array("RPPairing".utf8)
    static let wireProtocolVersion = 19

    static func handshakeFrame() -> Data {
        let request: [String: Any] = [
            "originatedBy": "host",
            "sequenceNumber": 0,
            "message": ["plain": ["_0": ["request": ["_0": ["handshake": ["_0": [
                "wireProtocolVersion": wireProtocolVersion,
                "hostOptions": ["attemptPairVerify": true],
            ]]]]]]],
        ]
        let body = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        var frame = Data(magic)
        var length = UInt16(body.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    /// Reads one frame over a blocking socket.
    static func readFrame(_ fd: Int32, until deadline: Date) -> (body: Data?, note: String) {
        let header = Sock.receive(fd, count: 11, until: deadline)
        return frame(header: (header.data, header.end)) { count in
            let piece = Sock.receive(fd, count: count, until: deadline)
            return (piece.data, piece.end)
        }
    }

    /// Parses a header already read, then pulls the body with `readBody`.
    static func frame(header: (data: Data, end: String?), readBody: (Int) -> (Data, String?)) -> (body: Data?, note: String) {
        let bytes = [UInt8](header.data)
        guard bytes.count == 11 else {
            let tail = header.end.map { ", \($0)" } ?? ""
            return (nil, "no frame header: \(bytes.count) bytes \(Sock.hex(bytes))\(tail)")
        }
        let magicOk = Array(bytes.prefix(9)) == magic
        let length = Int(bytes[9]) << 8 | Int(bytes[10])
        let magicNote = magicOk ? "RPPairing" : "magic \(Sock.hex(bytes.prefix(9)))"
        let body = readBody(length)
        guard body.0.count == length else {
            let tail = body.1.map { ", \($0)" } ?? ""
            return (nil, "frame body cut at \(body.0.count)/\(length)\(tail)")
        }
        return (body.0, "frame \(magicNote) + \(length) bytes")
    }

    /// Every key and value of the reply JSON, one per line.
    static func describe(label: String, body: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            let text = String(data: body, encoding: .utf8) ?? Sock.hex(body.prefix(64))
            return ["\(label) reply is not JSON: \(text)"]
        }
        return flatten(object, prefix: "\(label) reply").sorted()
    }

    private static func flatten(_ value: Any, prefix: String) -> [String] {
        if let dictionary = value as? [String: Any] {
            if dictionary.isEmpty { return ["\(prefix) = {}"] }
            return dictionary.keys.flatMap { flatten(dictionary[$0]!, prefix: "\(prefix).\($0)") }
        }
        if let array = value as? [Any] {
            if array.isEmpty { return ["\(prefix) = []"] }
            return array.enumerated().flatMap { flatten($1, prefix: "\(prefix)[\($0)]") }
        }
        return ["\(prefix) = \(value)"]
    }
}

/// A Network.framework connection that sends and receives whole `RPPairing`
/// frames, used for the Bonjour-resolved endpoints so iOS resolves whatever
/// address and port the service advertises.
final class FramedConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "phoneuse.probe.remotepairing")
    private var buffer = Data()

    init(to endpoint: NWEndpoint, using parameters: NWParameters) {
        connection = NWConnection(to: endpoint, using: parameters)
    }

    func cancel() { connection.cancel() }

    var resolvedRemote: String { connection.currentPath?.remoteEndpoint.map { "\($0)" } ?? "?" }

    var resolvedInterfaces: String {
        connection.currentPath?.availableInterfaces.map(\.name).joined(separator: ",") ?? "?"
    }

    var resolvedPort: UInt16? {
        if case .hostPort(_, let port)? = connection.currentPath?.remoteEndpoint { return port.rawValue }
        return nil
    }

    /// Returns nil once the connection is ready, or the reason it is not.
    func ready(timeout: TimeInterval) async -> String? {
        let finished = Locked(false)
        return await withCheckedContinuation { continuation in
            let settle: @Sendable (String?) -> Void = { text in
                guard finished.update({ done -> Bool in defer { done = true }; return !done }) else { return }
                continuation.resume(returning: text)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: settle(nil)
                case .failed(let error): settle(NetworkProbe.describe(error))
                case .waiting(let error): settle("waiting, \(NetworkProbe.describe(error))")
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { settle("timed out") }
        }
    }

    func send(_ data: Data) async -> String? {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error.map { NetworkProbe.describe($0) })
            })
        }
    }

    func readFrame(until deadline: Date) async -> (body: Data?, note: String) {
        let header = await receive(11, until: deadline)
        let body = await receive(Int.max, until: deadline, headerLength: header.0)
        return RemotePairing.frame(header: (header.0, header.1)) { _ in body }
    }

    /// Pulls bytes until `count` have arrived, the peer closes, an error or the
    /// deadline. When `headerLength` names a byte count parsed from a header
    /// just read, it is used in place of `count`.
    private func receive(_ count: Int, until deadline: Date, headerLength: Data? = nil) async -> (Data, String?) {
        var wanted = count
        if let headerLength, headerLength.count == 11 {
            let bytes = [UInt8](headerLength)
            wanted = Int(bytes[9]) << 8 | Int(bytes[10])
        } else if headerLength != nil {
            return (Data(), nil)
        }
        while buffer.count < wanted {
            if deadline.timeIntervalSinceNow <= 0 { return (take(min(wanted, buffer.count)), "timed out") }
            let chunk = await receiveChunk(until: deadline)
            if let note = chunk.1 { return (take(min(wanted, buffer.count)), note) }
            guard let data = chunk.0 else { return (take(min(wanted, buffer.count)), "closed by peer") }
            buffer.append(data)
        }
        return (take(wanted), nil)
    }

    private func take(_ count: Int) -> Data {
        let piece = buffer.prefix(count)
        buffer.removeFirst(min(count, buffer.count))
        return Data(piece)
    }

    private func receiveChunk(until deadline: Date) async -> (Data?, String?) {
        let finished = Locked(false)
        return await withCheckedContinuation { continuation in
            let settle: @Sendable (Data?, String?) -> Void = { data, note in
                guard finished.update({ done -> Bool in defer { done = true }; return !done }) else { return }
                continuation.resume(returning: (data, note))
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65535) { content, _, isComplete, error in
                if let error { settle(nil, NetworkProbe.describe(error)); return }
                if let content, !content.isEmpty { settle(content, nil); return }
                if isComplete { settle(nil, "closed by peer"); return }
                settle(Data(), nil)
            }
            let milliseconds = max(0, deadline.timeIntervalSinceNow) * 1000 + 1
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(milliseconds))) { settle(nil, "timed out") }
        }
    }
}

enum ConnectOutcome {
    case connected(fd: Int32, text: String)
    case refused(String)
    case timedOut(String)
    case failed(String)

    var text: String {
        switch self {
        case .connected(_, let text): return text
        case .refused(let text), .timedOut(let text), .failed(let text): return text
        }
    }
}

/// BSD socket helpers that report errno exactly.
enum Sock {
    static func connect(to target: sockaddr_storage, from source: sockaddr_storage? = nil, timeout: TimeInterval) -> ConnectOutcome {
        let started = Date()
        let fd = socket(Int32(target.ss_family), SOCK_STREAM, 0)
        guard fd >= 0 else { return .failed("socket \(errnoText(errno))") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        if let source {
            var bindable = with(port: 0, source)
            let bound = withSockaddr(&bindable) { bind(fd, $0, $1) }
            if bound != 0 {
                let code = errno
                close(fd)
                return .failed("bind \(errnoText(code))")
            }
        }

        var destination = target
        let result = withSockaddr(&destination) { Darwin.connect(fd, $0, $1) }
        if result != 0 {
            let code = errno
            if code != EINPROGRESS {
                close(fd)
                return failure(code, started)
            }
            var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&waiting, 1, Int32(timeout * 1000))
            if ready == 0 {
                close(fd)
                return .timedOut("timed out after \(milliseconds(since: started)) ms")
            }
            if ready < 0 {
                let code = errno
                close(fd)
                return .failed("poll \(errnoText(code))")
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            if socketError != 0 {
                close(fd)
                return failure(socketError, started)
            }
        }
        let ends = target.ss_family == sa_family_t(AF_UNIX) ? "" : ", local \(name(of: fd, peer: false)), peer \(name(of: fd, peer: true))"
        return .connected(fd: fd, text: "connected in \(milliseconds(since: started)) ms\(ends)")
    }

    private static func failure(_ code: Int32, _ started: Date) -> ConnectOutcome {
        let text = "\(errnoText(code)) after \(milliseconds(since: started)) ms"
        switch code {
        case ECONNREFUSED: return .refused("refused, \(text)")
        case ETIMEDOUT: return .timedOut("timed out, \(text)")
        default: return .failed("failed, \(text)")
        }
    }

    static func sendAll(_ fd: Int32, _ data: Data, until deadline: Date) -> String? {
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let sent = bytes.withUnsafeBufferPointer { send(fd, $0.baseAddress! + offset, bytes.count - offset, 0) }
            if sent >= 0 {
                offset += sent
                continue
            }
            let code = errno
            if code == EINTR { continue }
            guard code == EAGAIN else { return "send \(errnoText(code))" }
            var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&waiting, 1, remaining(until: deadline)) == 0 { return "send timed out" }
        }
        return nil
    }

    /// Reads until `count` bytes arrive, the peer closes, an error, or the deadline.
    static func receive(_ fd: Int32, count: Int, until deadline: Date) -> (data: Data, end: String?) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while data.count < count {
            if deadline.timeIntervalSinceNow <= 0 { return (data, "timed out") }
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, remaining(until: deadline))
            if ready == 0 { return (data, "timed out") }
            if ready < 0 {
                let code = errno
                if code == EINTR { continue }
                return (data, "poll \(errnoText(code))")
            }
            let received = recv(fd, &buffer, count - data.count, 0)
            if received > 0 {
                data.append(contentsOf: buffer[0..<received])
            } else if received == 0 {
                return (data, "closed by peer")
            } else {
                let code = errno
                if code == EAGAIN || code == EINTR { continue }
                return (data, "recv \(errnoText(code))")
            }
        }
        return (data, nil)
    }

    private static func remaining(until deadline: Date) -> Int32 {
        Int32(max(0, deadline.timeIntervalSinceNow) * 1000) + 1
    }

    static func milliseconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    // MARK: Addresses

    static func withSockaddr<T>(_ storage: inout sockaddr_storage, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        let length = socklen_t(storage.ss_len)
        return withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
        }
    }

    /// Copies an address from getifaddrs. Link-local IPv6 addresses come with
    /// the scope embedded in bytes 2 and 3; it moves into `sin6_scope_id`.
    static func storage(copying address: UnsafePointer<sockaddr>, interface: String?) -> sockaddr_storage {
        var storage = sockaddr_storage()
        let length = min(Int(address.pointee.sa_len), MemoryLayout<sockaddr_storage>.size)
        withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: UnsafeRawBufferPointer(start: address, count: length)) }
        if storage.ss_len == 0 { storage.ss_len = UInt8(length) }
        guard Int32(storage.ss_family) == AF_INET6 else { return storage }
        withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { six in
                var embedded: UInt32 = 0
                withUnsafeMutableBytes(of: &six.pointee.sin6_addr) { bytes in
                    let linkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
                    guard linkLocal else { return }
                    embedded = UInt32(bytes[2]) << 8 | UInt32(bytes[3])
                    bytes[2] = 0
                    bytes[3] = 0
                    if embedded == 0, let interface { embedded = if_nametoindex(interface) }
                }
                if six.pointee.sin6_scope_id == 0 { six.pointee.sin6_scope_id = embedded }
            }
        }
        return storage
    }

    static func storage(numeric text: String) -> sockaddr_storage? {
        var storage = sockaddr_storage()
        if text.contains(":") {
            var six = sockaddr_in6()
            six.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            six.sin6_family = sa_family_t(AF_INET6)
            guard inet_pton(AF_INET6, text, &six.sin6_addr) == 1 else { return nil }
            storage = holding(six)
        } else {
            var four = sockaddr_in()
            four.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            four.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, text, &four.sin_addr) == 1 else { return nil }
            storage = holding(four)
        }
        return storage
    }

    static func storage(unixPath path: String) -> sockaddr_storage? {
        var unix = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: unix.sun_path) else { return nil }
        unix.sun_family = sa_family_t(AF_UNIX)
        unix.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &unix.sun_path) { $0.copyBytes(from: bytes) }
        return holding(unix)
    }

    private static func holding<Address>(_ address: Address) -> sockaddr_storage {
        var storage = sockaddr_storage()
        withUnsafeBytes(of: address) { source in
            withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: source) }
        }
        return storage
    }

    static func with(port: UInt16, _ address: sockaddr_storage) -> sockaddr_storage {
        var storage = address
        withUnsafeMutablePointer(to: &storage) { pointer in
            switch Int32(pointer.pointee.ss_family) {
            case AF_INET:
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port = port.bigEndian }
            case AF_INET6:
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_port = port.bigEndian }
            default:
                break
            }
        }
        return storage
    }

    /// Numeric address with its scope, plus the port when it is set.
    static func text(_ address: sockaddr_storage) -> String {
        var storage = address
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        var service = [CChar](repeating: 0, count: Int(NI_MAXSERV))
        let result = withSockaddr(&storage) { pointer, length in
            getnameinfo(pointer, length, &host, socklen_t(host.count), &service, socklen_t(service.count), NI_NUMERICHOST | NI_NUMERICSERV)
        }
        guard result == 0 else { return "(getnameinfo \(String(cString: gai_strerror(result))))" }
        let hostText = String(cString: host)
        let port = String(cString: service)
        guard port != "0", !port.isEmpty else { return hostText }
        return Int32(address.ss_family) == AF_INET6 ? "[\(hostText)]:\(port)" : "\(hostText):\(port)"
    }

    static func name(of fd: Int32, peer: Bool) -> String {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let result = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                peer ? getpeername(fd, $0, &length) : getsockname(fd, $0, &length)
            }
        }
        guard result == 0 else { return "(\(peer ? "getpeername" : "getsockname") \(errnoText(errno)))" }
        return text(storage)
    }

    static func linkText(_ address: UnsafePointer<sockaddr>) -> String {
        address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
            let dl = link.pointee
            let offset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(dl.sdl_nlen)
            let raw = UnsafeRawPointer(link) + offset
            let bytes = (0..<Int(dl.sdl_alen)).map { raw.load(fromByteOffset: $0, as: UInt8.self) }
            let hardware = bytes.isEmpty ? "no hardware address" : bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
            return "\(hardware) type \(dl.sdl_type) index \(dl.sdl_index)"
        }
    }

    // MARK: Text

    static func flagNames(_ flags: UInt32) -> String {
        let names: [(Int32, String)] = [
            (IFF_UP, "UP"), (IFF_BROADCAST, "BROADCAST"), (IFF_DEBUG, "DEBUG"), (IFF_LOOPBACK, "LOOPBACK"),
            (IFF_POINTOPOINT, "POINTOPOINT"), (IFF_NOTRAILERS, "NOTRAILERS"), (IFF_RUNNING, "RUNNING"),
            (IFF_NOARP, "NOARP"), (IFF_PROMISC, "PROMISC"), (IFF_ALLMULTI, "ALLMULTI"), (IFF_OACTIVE, "OACTIVE"),
            (IFF_SIMPLEX, "SIMPLEX"), (IFF_LINK0, "LINK0"), (IFF_LINK1, "LINK1"), (IFF_LINK2, "LINK2"),
            (IFF_MULTICAST, "MULTICAST"),
        ]
        let set = names.filter { flags & UInt32($0.0) != 0 }.map(\.1)
        return set.isEmpty ? "none" : set.joined(separator: ",")
    }

    static func errnoText(_ code: Int32) -> String {
        let names: [Int32: String] = [
            EPERM: "EPERM", ENOENT: "ENOENT", EINTR: "EINTR", EBADF: "EBADF", EACCES: "EACCES", EINVAL: "EINVAL",
            EPIPE: "EPIPE", EAGAIN: "EAGAIN", EINPROGRESS: "EINPROGRESS", EALREADY: "EALREADY", ENOTSOCK: "ENOTSOCK",
            EPROTOTYPE: "EPROTOTYPE", EPROTONOSUPPORT: "EPROTONOSUPPORT", EAFNOSUPPORT: "EAFNOSUPPORT",
            EADDRINUSE: "EADDRINUSE", EADDRNOTAVAIL: "EADDRNOTAVAIL", ENETDOWN: "ENETDOWN",
            ENETUNREACH: "ENETUNREACH", ECONNABORTED: "ECONNABORTED", ECONNRESET: "ECONNRESET",
            ENOTCONN: "ENOTCONN", ETIMEDOUT: "ETIMEDOUT", ECONNREFUSED: "ECONNREFUSED", EHOSTDOWN: "EHOSTDOWN",
            EHOSTUNREACH: "EHOSTUNREACH", ENOTSUP: "ENOTSUP",
        ]
        return "errno \(code) \(names[code] ?? "?") (\(String(cString: strerror(code))))"
    }

    static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    static func describe(_ plist: Any) -> String {
        if let dictionary = plist as? [String: Any] {
            return dictionary.keys.sorted().map { "\($0)=\(describe(dictionary[$0]!))" }.joined(separator: "; ")
        }
        if let data = plist as? Data { return "<\(data.count) bytes>" }
        return String(describing: plist)
    }
}

/// Network.framework helpers, used for Bonjour and to compare NWError codes
/// with the BSD errno for the same address.
enum NetworkProbe {
    static func connect(to endpoint: NWEndpoint, parameters: NWParameters? = nil, timeout: TimeInterval) async -> String {
        let connection = NWConnection(to: endpoint, using: parameters ?? NWParameters(tls: nil, tcp: NWProtocolTCP.Options()))
        let queue = DispatchQueue(label: "phoneuse.probe.connection")
        let started = Date()
        let finished = Locked(false)
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (String) -> Void = { text in
                let first = finished.update { done -> Bool in
                    defer { done = true }
                    return !done
                }
                guard first else { return }
                connection.cancel()
                continuation.resume(returning: "\(text) after \(Sock.milliseconds(since: started)) ms")
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let path = connection.currentPath
                    let local = path?.localEndpoint.map { "\($0)" } ?? "?"
                    let remote = path?.remoteEndpoint.map { "\($0)" } ?? "?"
                    let interfaces = path?.availableInterfaces.map(\.name).joined(separator: ",") ?? "?"
                    finish("connected, local \(local), remote \(remote), interfaces \(interfaces)")
                case .failed(let error):
                    finish(isRefused(error) ? "refused, \(describe(error))" : "failed, \(describe(error))")
                case .waiting(let error):
                    finish(isRefused(error) ? "refused (waiting), \(describe(error))" : "waiting, \(describe(error))")
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish("timed out") }
        }
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            return "POSIX \(Sock.errnoText(code.rawValue))"
        case .dns(let code):
            return "DNS \(code)\(code == -65570 ? " PolicyDenied" : "")"
        case .tls(let status):
            return "TLS \(status)"
        case .wifiAware(let wifiAwareError):
            return "Wi-Fi Aware \(wifiAwareError)"
        @unknown default:
            return "\(error)"
        }
    }

    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error, code == -65570 { return true }
        return false
    }

    static func isRefused(_ error: NWError) -> Bool {
        if case .posix(let code) = error, code == .ECONNREFUSED { return true }
        return false
    }

    static func describe(_ result: NWBrowser.Result) -> String {
        var text = "\(result.endpoint)"
        let interfaces = result.interfaces.map { "\($0.name)(\($0.type))" }.joined(separator: ",")
        text += " on \(interfaces.isEmpty ? "no interface" : interfaces)"
        if case .bonjour(let record) = result.metadata {
            let entries = record.dictionary.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            if !entries.isEmpty { text += " txt \(entries.joined(separator: " "))" }
        }
        return text
    }
}
