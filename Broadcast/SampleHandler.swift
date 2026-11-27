import CoreMedia
import ReplayKit

/// Receives every frame of the display while a screen broadcast runs and
/// reports where the character is.
final class SampleHandler: RPBroadcastSampleHandler {
    private var finder = CharacterFinder()
    private let character = ScreenLink.Sender(channel: ScreenLink.characterChannel)
    private let screen = ScreenLink.Sender(channel: ScreenLink.screenChannel)
    private var last: ScreenLink.Sighting?
    private var announcedSize = 0
    private var keeper = FrameKeeper()
    private var plate = CleanPlate()
    private var shapeReceiver: ScreenLink.Receiver?
    private var offReceiver: ScreenLink.Receiver?
    private var windowRatio: CGFloat = 1
    private var lastSeen: TimeInterval = 0
    private var captureReceiver: ScreenLink.Receiver?
    private let lock = NSLock()
    private var pendingCapture: UInt64?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        last = nil
        announcedSize = 0
        captureReceiver = ScreenLink.Receiver(channel: ScreenLink.captureChannel, queue: .global()) { [weak self] value in
            guard let self else { return }
            self.lock.lock()
            self.pendingCapture = value
            self.lock.unlock()
        }
        offReceiver = ScreenLink.Receiver(channel: ScreenLink.offChannel, queue: .main) { [weak self] _ in
            let reason = NSError(
                domain: "dev.alara.phoneuse", code: 0,
                userInfo: [NSLocalizedFailureReasonErrorKey: "Claude is off and no longer watching the screen."])
            self?.finishBroadcastWithError(reason)
        }
        shapeReceiver = ScreenLink.Receiver(channel: ScreenLink.shapeChannel, queue: .global()) { [weak self] value in
            guard let self else { return }
            self.lock.lock()
            self.windowRatio = CGFloat(max(1, value))
            self.lock.unlock()
        }
    }

    /// The area of the display the floating window covers, worked out from
    /// where the character is. The character is 14/20 of the window's height
    /// wide and sits at the right end of a window that may be several times
    /// wider than tall.
    private func windowArea(around found: (x: Int, y: Int, width: Int, height: Int), ratio: CGFloat) -> CGRect {
        let side = CGFloat(found.width) * 20 / 14
        let centerX = CGFloat(found.x) + CGFloat(found.width) / 2
        let centerY = CGFloat(found.y) + CGFloat(found.height) / 2
        let margin = side * 0.2
        return CGRect(
            x: centerX + side / 2 - side * ratio - margin, y: centerY - side / 2 - margin,
            width: side * ratio + margin * 2, height: side + margin * 2)
    }

    /// Sends the app the frame from the requested moment and the picture of
    /// what lies under the requested point.
    private func capture(_ request: ScreenLink.CaptureRequest) {
        if let then = keeper.frame(nearest: TimeInterval(request.milliseconds) / 1000) {
            FramePost.send(kind: FramePost.release, width: then.width, height: then.height, pixels: then.pixels)
        }
        if let under = plate.crop(centerX: request.x, centerY: request.y, width: 1024, height: 560) {
            FramePost.send(kind: FramePost.under, width: under.width, height: under.height, pixels: under.pixels)
        }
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

        keeper.keep(buffer)
        lock.lock()
        let request = pendingCapture
        pendingCapture = nil
        let ratio = windowRatio
        lock.unlock()

        let found = finder.find(in: buffer)
        if let request {
            capture(ScreenLink.CaptureRequest(packed: request))
        }
        let now = CACurrentMediaTime()
        if let found {
            lastSeen = now
            plate.update(with: buffer, skipping: windowArea(around: found, ratio: ratio))
        } else if now - lastSeen > 1 {
            plate.update(with: buffer, skipping: nil)
        }
        let sighting = found.map { ScreenLink.Sighting(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            ?? ScreenLink.Sighting(x: 0, y: 0, width: 0, height: 0)
        if sighting != last {
            last = sighting
            character.send(sighting.packed)
        }
    }

    override func broadcastFinished() {
        screen.send(0)
    }
}
