import Foundation
import notify

/// Carries the character's position on the display from the screen broadcast
/// extension to the app. Each message is one 64-bit value on a system-wide
/// notification channel.
enum ScreenLink {
    static let characterChannel = "dev.alara.phoneuse.character"
    static let screenChannel = "dev.alara.phoneuse.screen"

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
