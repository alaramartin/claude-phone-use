import Foundation
import Network
import notify

/// Carries the character's position on the display from the screen broadcast
/// extension to the app. Each message is one 64-bit value on a system-wide
/// notification channel.
enum ScreenLink {
    static let characterChannel = "dev.alara.phoneuse.character"
    static let screenChannel = "dev.alara.phoneuse.screen"
    /// App to extension: send the whole picture of the display now.
    static let plateChannel = "dev.alara.phoneuse.plate"
    /// App to extension: stop watching the screen.
    static let offChannel = "dev.alara.phoneuse.off"
    /// App to extension: the floating window's shape. See `Shape`.
    static let shapeChannel = "dev.alara.phoneuse.shape"
    /// Port on this device where the app receives pictures from the extension.
    static let wirePort: UInt16 = 47611

    /// The character's body is this fraction of the floating window's height
    /// wide, and sits in the middle of a square at the window's right end.
    static let characterFraction: CGFloat = 0.56

    /// How many times wider than tall the floating window is, and its height
    /// in display pixels.
    struct Shape: Equatable {
        var ratio: Int
        var sidePixels: Int

        var packed: UInt64 { UInt64(ratio & 0xFF) | UInt64(sidePixels & 0xFFFF) << 8 }

        init(ratio: Int, sidePixels: Int) {
            self.ratio = ratio
            self.sidePixels = sidePixels
        }

        init(packed: UInt64) {
            ratio = max(1, Int(packed & 0xFF))
            sidePixels = Int(packed >> 8 & 0xFFFF)
        }
    }

    /// Current value on a channel.
    static func read(_ channel: String) -> UInt64 {
        var token: Int32 = 0
        guard notify_register_check(channel, &token) == 0 else { return 0 }
        defer { notify_cancel(token) }
        var value: UInt64 = 0
        notify_get_state(token, &value)
        return value
    }

    /// Bounding box of the character's body in display pixels, and whether
    /// the system has dimmed the floating window, which it does when the
    /// window is tapped.
    struct Sighting: Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int
        var dimmed = false

        var packed: UInt64 {
            UInt64(x & 0xFFFF) << 48 | UInt64(y & 0xFFFF) << 32 | UInt64(width & 0xFFFF) << 16
                | UInt64(height & 0x7FFF) | (dimmed ? 0x8000 : 0)
        }

        init(x: Int, y: Int, width: Int, height: Int, dimmed: Bool = false) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.dimmed = dimmed
        }

        init(packed: UInt64) {
            x = Int(packed >> 48 & 0xFFFF)
            y = Int(packed >> 32 & 0xFFFF)
            width = Int(packed >> 16 & 0xFFFF)
            height = Int(packed & 0x7FFF)
            dimmed = packed & 0x8000 != 0
        }

        var isEmpty: Bool { width == 0 || height == 0 }
    }

    final class Sender {
        private var token: Int32 = 0
        private let channel: String

        init(channel: String) {
            self.channel = channel
            notify_register_check(channel, &token)
        }

        func send(_ value: UInt64) {
            notify_set_state(token, value)
            notify_post(channel)
        }
    }

    final class Receiver {
        private var token: Int32 = 0

        init(channel: String, queue: DispatchQueue = .main, handler: @escaping (UInt64) -> Void) {
            notify_register_dispatch(channel, &token, queue) { token in
                var value: UInt64 = 0
                notify_get_state(token, &value)
                handler(value)
            }
        }

        deinit {
            notify_cancel(token)
        }
    }
}

/// Pictures and text sent from the extension to the app over one local
/// connection. Each message is a 16-byte header (kind, two numbers, byte
/// count, each 32-bit little-endian) followed by the bytes.
enum Wire {
    /// The whole display without the floating window. Numbers are width and
    /// height, bytes are RGB.
    static let plate: UInt32 = 3

    /// The extension's end.
    final class Outlet {
        private let queue = DispatchQueue(label: "phoneuse.wire.out")
        private var connection: NWConnection?
        private var droppableInFlight = false

        private func open() -> NWConnection {
            if let connection, connection.state != .cancelled {
                if case .failed = connection.state {} else { return connection }
            }
            let fresh = NWConnection(
                host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: ScreenLink.wirePort)!, using: .tcp)
            fresh.stateUpdateHandler = { [weak self, weak fresh] state in
                switch state {
                case .failed, .cancelled, .waiting:
                    self?.queue.async {
                        if self?.connection === fresh {
                            fresh?.cancel()
                            self?.connection = nil
                            self?.droppableInFlight = false
                        }
                    }
                default:
                    break
                }
            }
            fresh.start(queue: queue)
            connection = fresh
            return fresh
        }

        /// Sends a message. A droppable message is skipped while the one
        /// before it is still on its way.
        func send(kind: UInt32, _ first: UInt32, _ second: UInt32, _ bytes: Data, droppable: Bool = false) {
            queue.async {
                if droppable {
                    guard !self.droppableInFlight else { return }
                    self.droppableInFlight = true
                }
                var message = Data(capacity: 16 + bytes.count)
                for value in [kind, first, second, UInt32(bytes.count)] {
                    withUnsafeBytes(of: value.littleEndian) { message.append(contentsOf: $0) }
                }
                message.append(bytes)
                self.open().send(content: message, completion: .contentProcessed { [weak self] _ in
                    if droppable { self?.queue.async { self?.droppableInFlight = false } }
                })
            }
        }
    }

    /// The app's end.
    final class Inlet {
        private var listener: NWListener?
        private let queue = DispatchQueue(label: "phoneuse.wire.in")
        private let handler: (UInt32, UInt32, UInt32, Data) -> Void

        init(handler: @escaping (UInt32, UInt32, UInt32, Data) -> Void) {
            self.handler = handler
        }

        func start() throws {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: ScreenLink.wirePort)!)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                self.read(connection, pending: Data())
            }
            listener.start(queue: queue)
            self.listener = listener
        }

        private func read(_ connection: NWConnection, pending: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
                guard let self else { return }
                var pending = pending
                if let data { pending.append(data) }
                while pending.count >= 16 {
                    let fields = pending.prefix(16).withUnsafeBytes { raw in
                        (0..<4).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
                    }
                    let total = 16 + Int(fields[3])
                    guard pending.count >= total else { break }
                    let start = pending.startIndex
                    self.handler(fields[0], fields[1], fields[2], pending.subdata(in: start + 16..<start + total))
                    pending = pending.subdata(in: start + total..<pending.endIndex)
                }
                if complete || error != nil {
                    connection.cancel()
                    return
                }
                self.read(connection, pending: pending)
            }
        }
    }
}
