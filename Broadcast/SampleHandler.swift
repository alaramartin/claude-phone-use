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
    }

    /// Sends the app the frame from the requested moment and the frame on
    /// screen now.
    private func capture(momentMilliseconds: UInt64, current buffer: CVPixelBuffer) {
        if let then = keeper.frame(nearest: TimeInterval(momentMilliseconds) / 1000) {
            FramePost.send(kind: FramePost.release, width: then.width, height: then.height, pixels: then.pixels)
        }
        if let now = FrameKeeper.image(from: buffer, step: 2) {
            FramePost.send(kind: FramePost.after, width: now.width, height: now.height, pixels: now.pixels)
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
        lock.unlock()
        if let request {
            capture(momentMilliseconds: request, current: buffer)
        }

        let found = finder.find(in: buffer)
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
