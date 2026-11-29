import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A TCP connection on a plain BSD socket. On the Mac, Network.framework connections to the
/// iPhone's USB network interface are refused writes, while a BSD socket on the same address works.
public final class BSDStream: ByteStream {
    private let fd: Int32
    private let readQueue = DispatchQueue(label: "link.bsd.read")
    private let writeQueue = DispatchQueue(label: "link.bsd.write")
    private let closedFlag = Once()
    public let remoteHost: String
    public let remotePort: UInt16

    private init(fd: Int32, host: String, port: UInt16) {
        self.fd = fd
        self.remoteHost = host
        self.remotePort = port
    }

    /// Connects to `host` (which may carry a `%interface` scope) and `port`.
    public static func connect(host: String, port: UInt16, timeout: Double = 10) async throws -> BSDStream {
        try await withTimeout(timeout, "connecting to [\(host)]:\(port)") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BSDStream, Error>) in
                DispatchQueue.global().async {
                    do {
                        continuation.resume(returning: try connectBlocking(host: host, port: port))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private static func connectBlocking(host: String, port: UInt16) throws -> BSDStream {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw StreamError.failed("getaddrinfo \(host): \(String(cString: gai_strerror(status)))")
        }
        defer { freeaddrinfo(result) }
        var lastError: Int32 = 0
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let info = entry {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                var one: Int32 = 1
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                if Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                    return BSDStream(fd: fd, host: host, port: port)
                }
                lastError = errno
                Darwin.close(fd)
            } else {
                lastError = errno
            }
            entry = info.pointee.ai_next
        }
        throw StreamError.failed("connect [\(host)]:\(port): \(String(cString: strerror(lastError)))")
    }

    public func readSome(max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async { [fd] in
                var buffer = [UInt8](repeating: 0, count: max)
                let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, max, 0) }
                if count > 0 {
                    continuation.resume(returning: Data(buffer[0..<count]))
                } else if count == 0 {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(throwing: StreamError.failed("receive failed: \(String(cString: strerror(errno)))"))
                }
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async { [fd] in
                var offset = 0
                let bytes = [UInt8](data)
                while offset < bytes.count {
                    let sent = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + offset, bytes.count - offset, 0) }
                    if sent < 0 {
                        if errno == EINTR { continue }
                        continuation.resume(throwing: StreamError.failed("send failed: \(String(cString: strerror(errno)))"))
                        return
                    }
                    offset += sent
                }
                continuation.resume()
            }
        }
    }

    public func close() {
        closedFlag.run {
            shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    deinit { close() }
}
