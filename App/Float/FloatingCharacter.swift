import AVFoundation
import AVKit
import CoreMedia
import UIKit

/// Renders the character into a video layer and floats that layer over other
/// apps in a Picture in Picture window.
final class FloatingCharacter: NSObject, ObservableObject {
    static let shared = FloatingCharacter()

    @Published private(set) var isFloating = false
    @Published private(set) var isPossible = false
    @Published var controlsStyle = 2 {
        didSet { applyControlsStyle() }
    }

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var controller: AVPictureInPictureController?

    private let side = 240
    private let framesPerSecond = 12
    private let renderQueue = DispatchQueue(label: "phoneuse.render")
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var possibleObservation: NSKeyValueObservation?
    private let startTime = CACurrentMediaTime()

    func arm() {
        guard controller == nil, timer == nil else { return }
        let supported = AVPictureInPictureController.isPictureInPictureSupported()
        Lab.log("pip supported=\(supported)")
        guard supported else {
            displayLayer.videoGravity = .resizeAspect
            startRendering()
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            Lab.log("audio session error \(error)")
        }

        displayLayer.videoGravity = .resizeAspect
        startRendering()

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = true
        self.controller = controller
        applyControlsStyle()

        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Lab.log("pip possible=\(possible)")
            DispatchQueue.main.async { self?.isPossible = possible }
        }
    }

    func float() {
        Lab.log("float requested")
        controller?.startPictureInPicture()
    }

    func land() {
        Lab.log("land requested")
        controller?.stopPictureInPicture()
    }

    private func applyControlsStyle() {
        guard let controller, controller.responds(to: NSSelectorFromString("setControlsStyle:")) else { return }
        controller.setValue(controlsStyle, forKey: "controlsStyle")
        Lab.log("controlsStyle=\(controlsStyle)")
    }

    // MARK: Rendering

    private func startRendering() {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: side,
            kCVPixelBufferHeightKey: side,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)

        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / Double(framesPerSecond))
        timer.setEventHandler { [weak self] in self?.renderFrame() }
        timer.resume()
        self.timer = timer
    }

    private func renderFrame() {
        guard let pool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        {
            Mascot.draw(in: context, side: side, time: CACurrentMediaTime() - startTime)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        guard let sample = makeSampleBuffer(buffer) else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sample)
    }

    private func makeSampleBuffer(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(framesPerSecond)),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample)

        if let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension FloatingCharacter: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate willStart")
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate didStart")
        DispatchQueue.main.async { self.isFloating = true }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Lab.log("delegate failedToStart \(error)")
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate willStop")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate didStop")
        DispatchQueue.main.async { self.isFloating = false }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Lab.log("delegate restoreUserInterface")
        completionHandler(true)
    }
}

extension FloatingCharacter: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        Lab.log("delegate setPlaying \(playing)")
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        Lab.log("delegate renderSize \(newRenderSize.width)x\(newRenderSize.height)")
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        Lab.log("delegate skip \(skipInterval.seconds)")
        completionHandler()
    }
}
