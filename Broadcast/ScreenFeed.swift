import CoreVideo
import Foundation
import QuartzCore

/// Works on frames of the display. It reports where the character is and
/// whether the system has dimmed it, and keeps a picture of the display
/// without the floating window, which it sends the app on request.
final class ScreenFeed {
    /// Called when the app says to stop watching the screen.
    var onOff: (() -> Void)?

    private var finder = CharacterFinder()
    private let dimmedFinder = CharacterFinder.dimmed
    private var plate = CleanPlate()
    private let character = ScreenLink.Sender(channel: ScreenLink.characterChannel)
    private let screen = ScreenLink.Sender(channel: ScreenLink.screenChannel)
    private let wire = Wire.Outlet()
    private var receivers: [ScreenLink.Receiver] = []

    private let lock = NSLock()
    private var shape = ScreenLink.Shape(ratio: 1, sidePixels: 0)
    private var wantsPlate = false

    private var last: ScreenLink.Sighting?
    private var lastBright: ScreenLink.Sighting?
    private var wholeDisplayDimmed = false
    private var announcedSize = 0
    private var lastSeen: TimeInterval = 0

    func start() {
        last = nil
        announcedSize = 0
        shape = ScreenLink.Shape(packed: ScreenLink.read(ScreenLink.shapeChannel))
        receivers = [
            ScreenLink.Receiver(channel: ScreenLink.plateChannel, queue: .global()) { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.wantsPlate = true
                self.lock.unlock()
            },
            ScreenLink.Receiver(channel: ScreenLink.shapeChannel, queue: .global()) { [weak self] value in
                guard let self else { return }
                self.lock.lock()
                self.shape = ScreenLink.Shape(packed: value)
                self.lock.unlock()
            },
            ScreenLink.Receiver(channel: ScreenLink.offChannel, queue: .main) { [weak self] _ in
                self?.onOff?()
            },
        ]
    }

    /// The area of the display the floating window covers, in pixels, worked
    /// out from the character's edges.
    private func windowArea(left: Int, right: Int, top: Int, shape: ScreenLink.Shape) -> CGRect {
        let bodyWidth = CGFloat(right - left)
        let side = shape.sidePixels > 0 ? CGFloat(shape.sidePixels) : bodyWidth / ScreenLink.characterFraction
        let centerX = CGFloat(left + right) / 2
        let centerY = CGFloat(top) + bodyWidth * 9 / 14 / 2
        let width = side * CGFloat(shape.ratio)
        return CGRect(x: centerX + side / 2 - width, y: centerY - side / 2, width: width, height: side)
    }

    func process(_ buffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        if announcedSize != width << 16 | height {
            announcedSize = width << 16 | height
            let format = UInt64(CVPixelBufferGetPixelFormatType(buffer))
            screen.send(format << 32 | UInt64(width) << 16 | UInt64(height))
        }

        lock.lock()
        let shape = self.shape
        let sendPlate = wantsPlate
        wantsPlate = false
        lock.unlock()

        let now = CACurrentMediaTime()
        var sighting = ScreenLink.Sighting(x: 0, y: 0, width: 0, height: 0)
        var window: CGRect?
        var seen: (left: Int, right: Int, top: Int)?
        for candidate in finder.findAll(in: buffer) {
            if let edges = finder.edges(of: candidate, in: buffer), finder.isOnTile(edges, in: buffer) {
                seen = edges
                break
            }
        }
        if let edges = seen {
            let bodyWidth = edges.right - edges.left
            sighting = ScreenLink.Sighting(x: edges.left, y: edges.top, width: bodyWidth, height: bodyWidth * 9 / 14)
            window = windowArea(left: edges.left, right: edges.right, top: edges.top, shape: shape)
            lastBright = sighting
            wholeDisplayDimmed = false
        } else if let body = lastBright, now - lastSeen < 3,
            dimmedFinder.coverage(of: (body.x, body.y, body.width, body.height), in: buffer) > 0.2
        {
            // The system dims the window and may put a button over the
            // character, so the dimmed body is looked for where it last was.
            let area = windowArea(left: body.x, right: body.x + body.width, top: body.y, shape: shape)
            if last?.dimmed != true, !wholeDisplayDimmed,
                plate.brightness(of: buffer, against: area.insetBy(dx: -24, dy: -24)) < 0.85
            {
                // An alert or Control Center dims everything, the window
                // included. That is not a tap on the window.
                wholeDisplayDimmed = true
            }
            if !wholeDisplayDimmed {
                sighting = ScreenLink.Sighting(x: body.x, y: body.y, width: body.width, height: body.height, dimmed: true)
            }
            window = area
        }

        if let window {
            lastSeen = now
            plate.update(with: buffer, skipping: window.insetBy(dx: -4, dy: -4))
        } else if now - lastSeen > 1 {
            plate.update(with: buffer, skipping: nil)
        }

        if sendPlate {
            let size = plate.size
            if let pixels = plate.pixels(left: 0, top: 0, width: size.width, height: size.height) {
                wire.send(kind: Wire.plate, UInt32(size.width), UInt32(size.height), Data(pixels))
            }
        }

        if sighting != last {
            last = sighting
            character.send(sighting.packed)
        }
    }

    func finish() {
        screen.send(0)
    }
}
