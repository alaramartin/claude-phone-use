import CoreMedia
import ReplayKit

/// Receives every frame of the display while a screen broadcast runs and
/// hands it to the screen feed.
final class SampleHandler: RPBroadcastSampleHandler {
    private let feed = ScreenFeed()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        feed.onOff = { [weak self] in
            let reason = NSError(
                domain: "dev.alara.phoneuse", code: 0,
                userInfo: [NSLocalizedFailureReasonErrorKey: "Claude is off and no longer watching the screen."])
            self?.finishBroadcastWithError(reason)
        }
        feed.start()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        feed.process(buffer)
    }

    override func broadcastFinished() {
        feed.finish()
    }
}
