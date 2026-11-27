import Foundation

/// A UDP socket bound to a local port, talking to one remote host: the kernel's UDP stack on the
/// Mac, the userspace stack inside the tunnel on the phone.
///
/// The media stream needs the local port before the device's ports are known (it goes in the
/// start request), receives RTP from the device's sending port and sends RTCP to another port
/// the reply names, so the remote port is given per datagram rather than fixed at creation.
public protocol DatagramSocket: AnyObject {
    /// The local address and port the device sends to.
    var localAddress: String { get }
    var localPort: UInt16 { get }
    /// Sends one datagram to `port` on the remote host.
    func send(_ data: Data, toPort port: UInt16) async throws
    /// The next datagram from the remote host and the port it came from.
    func receive() async throws -> (data: Data, fromPort: UInt16)
    func close()
}

/// Opens a datagram socket to the device.
public typealias DatagramBinder = () async throws -> DatagramSocket

public enum DatagramError: Error, CustomStringConvertible {
    case noLocalAddress(String)
    case failed(String)

    public var description: String {
        switch self {
        case .noLocalAddress(let peer): return "no local interface address on the same network as \(peer)"
        case .failed(let why): return why
        }
    }
}

/// A `DatagramSocket` on the kernel's UDP stack: one BSD socket bound to a local port, which
/// receives from every port on the remote host and sends from that same port.
public final class KernelDatagramSocket: DatagramSocket {
    public let localAddress: String
    public let localPort: UInt16
    public let remoteHost: String

    private let fd: Int32
    private let remote: sockaddr_in6
    private let source: DispatchSourceRead
    private let received = AsyncQueue<(data: Data, fromPort: UInt16)>()
    private let closed = OnceFlag()

    private init(fd: Int32, localAddress: String, localPort: UInt16, remoteHost: String, remote: sockaddr_in6) {
        self.fd = fd
        self.localAddress = localAddress
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remote = remote
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "link.datagram"))
    }

    static func errorText(_ what: String) -> String {
        "\(what): \(String(cString: strerror(errno)))"
    }

    /// The IPv6 socket address for a numeric address, scope suffix included.
    static func address(_ text: String, port: UInt16 = 0) throws -> sockaddr_in6 {
        var hints = addrinfo()
        hints.ai_family = AF_INET6
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICHOST
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(text, nil, &hints, &list)
        guard status == 0, let first = list, let addr = first.pointee.ai_addr else {
            throw DatagramError.failed("\(text) is not an IPv6 address")
        }
        defer { freeaddrinfo(list) }
        var result = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
        result.sin6_port = port.bigEndian
        return result
    }

    /// Binds an ephemeral UDP port on `localAddress` for datagrams with `remoteHost`.
    public static func bind(localAddress: String, remoteHost: String) throws -> KernelDatagramSocket {
        var local = try address(localAddress)
        let remote = try address(remoteHost)
        let fd = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw DatagramError.failed(errorText("socket")) }
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard bound == 0 else {
            let text = errorText("bind to \(localAddress)")
            Darwin.close(fd)
            throw DatagramError.failed(text)
        }
        var name = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &name) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let socket = KernelDatagramSocket(fd: fd, localAddress: localAddress, localPort: UInt16(bigEndian: name.sin6_port),
                                          remoteHost: remoteHost, remote: remote)
        socket.start()
        return socket
    }

    /// Binds on this host's address in the tunnel that reaches `device`.
    public static func bind(toward device: String) throws -> KernelDatagramSocket {
        guard let local = InterfaceAddresses.local(sameNetworkAs: device) else { throw DatagramError.noLocalAddress(device) }
        return try bind(localAddress: local, remoteHost: device)
    }

    private func start() {
        let fd = self.fd
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var from = sockaddr_in6()
            var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let count = buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &length) }
                }
            }
            guard count >= 0 else { return }
            if Self.sameHost(from, remote) { received.push((Data(buffer[0..<count]), UInt16(bigEndian: from.sin6_port))) }
        }
    }

    static func sameHost(_ a: sockaddr_in6, _ b: sockaddr_in6) -> Bool {
        withUnsafeBytes(of: a.sin6_addr) { x in withUnsafeBytes(of: b.sin6_addr) { y in x.elementsEqual(y) } }
    }

    public func send(_ data: Data, toPort port: UInt16) async throws {
        var to = remote
        to.sin6_port = port.bigEndian
        let sent = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        guard sent == data.count else { throw DatagramError.failed(Self.errorText("UDP send to \(remoteHost) port \(port)")) }
    }

    public func receive() async throws -> (data: Data, fromPort: UInt16) {
        try await received.next()
    }

    public func close() {
        guard closed.take() else { return }
        source.cancel()
        received.finish(StreamError.closed)
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func take() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}

/// This host's interface addresses.
public enum InterfaceAddresses {
    public static func ipv6() -> [String] {
        var result: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            if let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET6) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(MemoryLayout<sockaddr_in6>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result.append(String(cString: host))
                }
            }
            cursor = entry.pointee.ifa_next
        }
        return result
    }

    /// The first 64 bits of an IPv6 address, or nil if it doesn't parse.
    public static func prefix64(_ address: String) -> [UInt8]? {
        let bare = address.split(separator: "%").first.map(String.init) ?? address
        var storage = in6_addr()
        guard inet_pton(AF_INET6, bare, &storage) == 1 else { return nil }
        return withUnsafeBytes(of: storage) { Array($0.prefix(8)) }
    }

    /// The local address in the same /64 as `peer`, which is how the CoreDevice tunnel numbers its two ends.
    public static func local(sameNetworkAs peer: String, candidates: [String] = ipv6()) -> String? {
        guard let want = prefix64(peer) else { return nil }
        let bare = peer.split(separator: "%").first.map(String.init) ?? peer
        return candidates.first { $0 != bare && !$0.hasPrefix("fe80") && prefix64($0) == want }
    }
}

/// A `DatagramSocket` over the userspace UDP stack inside the tunnel: a bound `UDPSocket` that
/// keeps only datagrams from the device.
public final class TunnelDatagramSocket: DatagramSocket {
    public let socket: UDPSocket
    public let device: IPv6Address

    public init(socket: UDPSocket, device: IPv6Address) {
        self.socket = socket
        self.device = device
    }

    /// Binds an ephemeral port on the tunnel's stack for datagrams with `device`.
    public static func bind(on net: NetStack, device: IPv6Address, localPort: UInt16 = 0) throws -> TunnelDatagramSocket {
        TunnelDatagramSocket(socket: try net.bindUDP(localPort: localPort), device: device)
    }

    public static func binder(net: NetStack, device: IPv6Address) -> DatagramBinder {
        { try bind(on: net, device: device) }
    }

    public var localAddress: String { socket.localAddress.description }
    public var localPort: UInt16 { socket.localPort }

    public func send(_ data: Data, toPort port: UInt16) async throws {
        try await socket.send(data, to: device, port: port)
    }

    public func receive() async throws -> (data: Data, fromPort: UInt16) {
        while true {
            let (data, address, port) = try await socket.receiveFrom()
            if address == device { return (data, port) }
        }
    }

    public func close() {
        socket.close()
    }
}
