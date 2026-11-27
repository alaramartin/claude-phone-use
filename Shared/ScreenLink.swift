import Foundation
import Network
import notify

/// Carries the character's position on the display from the screen broadcast
/// extension to the app. Each message is one 64-bit value on a system-wide
/// notification channel.
enum ScreenLink {
    static let characterChannel = "dev.alara.phoneuse.character"
    static let screenChannel = "dev.alara.phoneuse.screen"
    /// App to extension: send the frame from a moment and the picture under
    /// a point. See `CaptureRequest`.
    static let captureChannel = "dev.alara.phoneuse.capture"
    /// App to extension: stop watching the screen.
    static let offChannel = "dev.alara.phoneuse.off"
    /// App to extension: how many times wider than tall the floating window is.
    static let shapeChannel = "dev.alara.phoneuse.shape"

    /// A moment on the system clock in milliseconds and a point in display
    /// pixels, packed into one value.
    struct CaptureRequest {
        var milliseconds: UInt64
        var x: Int
        var y: Int

        var packed: UInt64 {
            (milliseconds & 0xFF_FFFF_FFFF) << 24 | UInt64(x & 0xFFF) << 12 | UInt64(y & 0xFFF)
        }

        init(milliseconds: UInt64, x: Int, y: Int) {
            self.milliseconds = milliseconds
            self.x = x
            self.y = y
        }

        init(packed: UInt64) {
            milliseconds = packed >> 24
            x = Int(packed >> 12 & 0xFFF)
            y = Int(packed & 0xFFF)
        }
    }
    /// Port on this device where the app receives saved frames.
    static let framePort: UInt16 = 47611

    /// Bounding box of the character in display pixels, plus a frame counter.
    struct Sighting: Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int

        var packed: UInt64 {
            UInt64(x & 0xFFFF) << 48 | UInt64(y & 0xFFFF) << 32 | UInt64(width & 0xFFFF) << 16 | UInt64(height & 0xFFFF)
        }

        init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        init(packed: UInt64) {
            x = Int(packed >> 48 & 0xFFFF)
            y = Int(packed >> 32 & 0xFFFF)
            width = Int(packed >> 16 & 0xFFFF)
            height = Int(packed & 0xFFFF)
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

/// One image sent from the extension to the app: a 16-byte header (kind,
/// width, height, byte count, each a 32-bit little-endian number) followed by
/// RGB pixels.
enum FramePost {
    static let release: UInt32 = 0
    static let under: UInt32 = 1

    static func send(kind: UInt32, width: Int, height: Int, pixels: [UInt8]) {
        var header = Data()
        for value in [kind, UInt32(width), UInt32(height), UInt32(pixels.count)] {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        let connection = NWConnection(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: ScreenLink.framePort)!, using: .tcp)
        connection.start(queue: .global())
        connection.send(content: header + Data(pixels), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

/// Receives images posted by the extension.
final class FrameInbox {
    private var listener: NWListener?
    private let handler: (UInt32, Int, Int, Data) -> Void

    init(handler: @escaping (UInt32, Int, Int, Data) -> Void) {
        self.handler = handler
    }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: ScreenLink.framePort)!)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, collected: Data())
        }
        listener.start(queue: .global())
        self.listener = listener
    }

    private func read(_ connection: NWConnection, collected: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            var collected = collected
            if let data { collected.append(data) }
            if collected.count >= 16 {
                let fields = (0..<4).map { index in
                    collected.subdata(in: index * 4..<index * 4 + 4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
                }
                if collected.count >= 16 + Int(fields[3]) {
                    self?.handler(fields[0], Int(fields[1]), Int(fields[2]), collected.subdata(in: 16..<16 + Int(fields[3])))
                    connection.cancel()
                    return
                }
            }
            if complete || error != nil {
                connection.cancel()
                return
            }
            self?.read(connection, collected: collected)
        }
    }
}
