import CoreMedia
import ReplayKit

/// Receives every frame of the display while a screen broadcast runs. It
/// reports where the character is, keeps a picture of the display without the
/// floating window, and sends the app the part of that picture the window
/// covers.
final class SampleHandler: RPBroadcastSampleHandler {
    private var finder = CharacterFinder()
    private var plate = CleanPlate()
    private let character = ScreenLink.Sender(channel: ScreenLink.characterChannel)
    private let screen = ScreenLink.Sender(channel: ScreenLink.screenChannel)
    private let wire = Wire.Outlet()
    private var receivers: [ScreenLink.Receiver] = []

    private let lock = NSLock()
    private var shape = ScreenLink.Shape(ratio: 1, sidePixels: 0)
    private var wantsPlate = false

    private var last: ScreenLink.Sighting?
    private var announcedSize = 0
    private var lastSeen: TimeInterval = 0
    private var lastPatch: TimeInterval = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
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
                let reason = NSError(
                    domain: "dev.alara.phoneuse", code: 0,
                    userInfo: [NSLocalizedFailureReasonErrorKey: "Claude is off and no longer watching the screen."])
                self?.finishBroadcastWithError(reason)
            },
        ]
    }

    override func broadcastAnnotated(withApplicationInfo applicationInfo: [AnyHashable: Any]) {
        guard let identifier = applicationInfo[RPApplicationInfoBundleIdentifierKey] as? String else { return }
        wire.send(kind: Wire.frontApp, 0, 0, Data(identifier.utf8))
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

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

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
        if let coarse = finder.find(in: buffer), let edges = finder.edges(of: coarse, in: buffer) {
            let bodyWidth = edges.right - edges.left
            sighting = ScreenLink.Sighting(x: edges.left, y: edges.top, width: bodyWidth, height: bodyWidth * 9 / 14)
            window = windowArea(left: edges.left, right: edges.right, top: edges.top, shape: shape)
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

        if let window, now - lastPatch >= 1.0 / 24 {
            let left = Int(window.minX.rounded()), top = Int(window.minY.rounded())
            let patchWidth = Int(window.width.rounded()), patchHeight = Int(window.height.rounded())
            if let pixels = plate.pixels(left: left, top: top, width: patchWidth, height: patchHeight) {
                lastPatch = now
                wire.send(
                    kind: Wire.patch, UInt32(patchWidth << 16 | patchHeight), UInt32(left << 16 | top),
                    Data(pixels), droppable: true)
            }
        }

        if sighting != last {
            last = sighting
            character.send(sighting.packed)
        }
    }

    override func broadcastFinished() {
        screen.send(0)
    }
}
