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
    /// 0 gives the floating window all of the system's buttons, 1 only close
    /// and return, 2 none. With 2 the window is at its smallest (124 points
    /// on the phone against 189) and never shows the system's buttons, and a
    /// tap on it brings this app on screen. With 0 or 1 a tap dims the window
    /// and shows the buttons instead.
    @Published var controlsStyle = 2 {
        didSet { applyControlsStyle() }
    }

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var controller: AVPictureInPictureController?

    private let side = 240
    private var frameWidth = 240
    private weak var content: FloatingContentView?
    private var frameRatio = 1
    /// Set when the app itself asks for the window to close, so that the
    /// system handing the screen back isn't taken for a tap on the character.
    private var stopRequestedByApp = false
    private let shape = ScreenLink.Sender(channel: ScreenLink.shapeChannel)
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
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.requiresLinearPlayback = true
        self.controller = controller
        if UserDefaults.standard.object(forKey: "labControlsStyle") != nil {
            controlsStyle = UserDefaults.standard.integer(forKey: "labControlsStyle")
        }
        applyControlsStyle()

        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Lab.log("pip possible=\(possible)")
            DispatchQueue.main.async { self?.isPossible = possible }
        }
    }

    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    private var startWaiters: [(Bool) -> Void] = []

    /// Starts the floating window and reports whether the system started it.
    @MainActor
    func floatAndWait(timeout: TimeInterval = 2.5) async -> Bool {
        arm()
        guard let controller else { return false }
        if controller.isPictureInPictureActive { return true }
        return await withCheckedContinuation { continuation in
            var finished = false
            let finish: (Bool) -> Void = { started in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: started)
            }
            startWaiters.append(finish)
            Lab.log("float requested by the switch, possible=\(controller.isPictureInPicturePossible)")
            let selector = NSSelectorFromString("startPictureInPicture")
            if UIApplication.shared.applicationState != .active, let proxy = self.proxy as? NSObject, proxy.responds(to: selector) {
                Lab.log("switch: asking the system's window manager directly")
                let raised = !PUTry { proxy.perform(selector) }
                if raised { Lab.log("switch: direct start raised") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    guard !finished else { return }
                    let active = PUReadBool(proxy, "isPictureInPictureActive")
                    Lab.log("switch: direct start active=\(active)")
                    if active { finish(true) } else { controller.startPictureInPicture() }
                }
            } else {
                controller.startPictureInPicture()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                if !finished { Lab.log("switch: no answer from the system after \(timeout) s") }
                finish(controller.isPictureInPictureActive)
            }
        }
    }

    private func answerStart(_ started: Bool) {
        DispatchQueue.main.async {
            let waiters = self.startWaiters
            self.startWaiters = []
            waiters.forEach { $0(started) }
            CharacterSwitch.shared.publish(started)
        }
    }

    func float() {
        Lab.log("float requested")
        controller?.startPictureInPicture()
    }

    func land() {
        Lab.log("land requested")
        stopRequestedByApp = true
        controller?.stopPictureInPicture()
    }

    /// Closes the floating window without bringing the app on screen. Works
    /// while another app is in front.
    func dismiss() {
        guard let proxy else {
            Lab.log("dismiss: no window manager, using the controller")
            controller?.stopPictureInPicture()
            return
        }
        let sent = PUSendBool(proxy, "stopPictureInPictureAndRestoreUserInterface:", false)
        Lab.log("dismiss requested, sent=\(sent)")
        if !sent { controller?.stopPictureInPicture() }
    }

    private func applyControlsStyle() {
        guard let controller, controller.responds(to: NSSelectorFromString("setControlsStyle:")) else { return }
        controller.setValue(controlsStyle, forKey: "controlsStyle")
        Lab.log("controlsStyle=\(controlsStyle)")
    }

    // MARK: System window features

    /// The system object that manages the floating window for this app.
    var proxy: AnyObject? {
        guard let controller else { return nil }
        if let adapter = PUTryValueForKey(controller, "platformAdapter") as AnyObject?,
            let proxy = PUTryValueForKey(adapter, "pegasusProxy") as AnyObject?
        {
            return proxy
        }
        return Introspector.find(className: "PGPictureInPictureProxy", from: controller)
    }

    /// Windows and view controllers the system holds for the floating window.
    func reportWindows() {
        for scene in UIApplication.shared.connectedScenes {
            let windows = (scene as? UIWindowScene)?.windows ?? []
            Lab.log("scene \(NSStringFromClass(type(of: scene))) role=\(scene.session.role.rawValue) state=\(scene.activationState.rawValue) windows=\(windows.map { "\(NSStringFromClass(type(of: $0))) \($0.frame) hidden=\($0.isHidden)" })")
        }
        guard let proxy else { return }
        for key in ["hostedWindow", "contentWindow", "rootViewController", "viewController", "requestedWindowScene"] {
            let value = Introspector.ivar(named: "_" + key, of: proxy)
            Lab.log("proxy._\(key) = \(value.map { String(describing: $0) } ?? "nil")")
        }
        if let window = Introspector.ivar(named: "_hostedWindow", of: proxy) as? UIWindow {
            WindowProbe.shared.watch(window)
        }
        if let window = Introspector.ivar(named: "_contentWindow", of: proxy) as? UIWindow {
            if !window.subviews.contains(where: { $0 is FloatingContentView }) {
                let content = FloatingContentView(frame: window.bounds)
                content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                window.addSubview(content)
                self.content = content
                Lab.log("content view added to floating window")
                publishShape()
            }
            WindowProbe.shared.watch(window)
        }
    }

    func installMenuItems() {
        guard let proxy else {
            Lab.log("menu items: no proxy")
            return
        }
        let entries = [("Ask Claude", "bubble.left.fill"), ("Send home", "arrow.down.right")]
        let items = entries.compactMap { title, symbol in
            PUMakePictureInPictureMenuItem(title, symbol) { Lab.log("menu item selected: \(title)") }
        }
        let sent = PUSendObject(proxy, "setMenuItems:", items as NSArray)
        Lab.log("menu items built=\(items.count) sent=\(sent)")
    }

    /// Widens the floating window into a pill showing the given text, or
    /// folds it back to the character alone.
    func showPill(_ text: FloatingContentView.PillText?) {
        content?.pill = text
        setFrameWidth(text == nil ? side : side * 3)
    }

    /// The pill's text field handlers: the first key typed, and return.
    func onPillInput(typing: @escaping () -> Void, submit: @escaping (String) -> Void) {
        content?.onTyping = typing
        content?.onSubmit = submit
    }

    /// Takes the system's dimming and buttons off the floating window by
    /// switching its controls off for a moment.
    func clearSystemControls() {
        guard UserDefaults.standard.object(forKey: "labKeepControls") == nil else { return }
        let style = controlsStyle
        guard style != 2 else { return }
        controlsStyle = 2
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.controlsStyle = style
        }
    }

    /// The smallest the system makes a square floating window, in points.
    private let smallestSide: CGFloat = 124
    private let tooBig = ScreenLink.Sender(channel: "dev.alara.phoneuse.window.big")

    /// The system starts the window at the size it was last left at, which
    /// can be most of the screen's width. The app can't set that size, so
    /// when the window is larger than the smallest it says so, and whatever
    /// can touch the screen for the user pinches it down.
    private func askToShrinkIfBig(triesLeft: Int) {
        guard triesLeft > 0, isActive, frameRatio == 1, let window = contentWindow else { return }
        let side = window.bounds.height
        guard side > smallestSide + 8 else { return }
        Lab.log("window is \(Int(side)) points; asking for it to be pinched smaller")
        ScreenTracker.shared.quiet(for: 4)
        tooBig.send(UInt64(Date().timeIntervalSince1970))
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.askToShrinkIfBig(triesLeft: triesLeft - 1) }
    }

    /// When the floating window last started.
    private(set) var startedAt: TimeInterval = 0

    /// Feeds a very wide frame for a moment and then a square one, to see how
    /// small a square the system settles on.
    func shrink(ratio: Int) {
        Lab.log("shrink through \(ratio):1")
        setFrameWidth(side * ratio)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.setFrameWidth(self.side)
        }
    }

    /// Tells the screen broadcast how wide and tall the floating window is.
    func publishShape() {
        let height = contentWindow?.bounds.height ?? 0
        let pixels = Int((height * ScreenTracker.shared.pixelsPerPoint).rounded())
        shape.send(ScreenLink.Shape(ratio: frameRatio, sidePixels: pixels).packed)
    }

    private func setFrameWidth(_ width: Int) {
        renderQueue.async {
            guard self.frameWidth != width else { return }
            self.frameWidth = width
            self.pool = nil
            self.frameRatio = width / self.side
            DispatchQueue.main.async {
                ScreenTracker.shared.expectReshape()
                self.publishShape()
            }
            Lab.log("frame size \(width)x\(self.side)")
        }
    }

    private var contentWindow: UIWindow? {
        proxy.flatMap { Introspector.ivar(named: "_contentWindow", of: $0) as? UIWindow }
    }

    func setStashed(_ stashed: Bool) {
        guard let proxy else { return }
        Lab.log("setStashed \(stashed) sent=\(PUSendBool(proxy, "setStashed:", stashed))")
    }

    func reportCapabilities() {
        guard let proxy else {
            Lab.log("capabilities: no proxy")
            return
        }
        Lab.log("proxy \(NSStringFromClass(type(of: proxy))) microCapable=\(PUReadBool(proxy, "_canBeShownInMicroPIPMode")) active=\(PUReadBool(proxy, "isPictureInPictureActive")) possible=\(PUReadBool(proxy, "isPictureInPicturePossible"))")
    }

    // MARK: Rendering

    private func startRendering() {
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / Double(framesPerSecond))
        timer.setEventHandler { [weak self] in self?.renderFrame() }
        timer.resume()
        self.timer = timer
    }

    private func makePool() {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: frameWidth,
            kCVPixelBufferHeightKey: side,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    private func renderFrame() {
        if pool == nil { makePool() }
        guard let pool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: frameWidth, height: side, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        {
            context.setFillColor(Mascot.tileColor)
            context.fill(CGRect(x: 0, y: 0, width: frameWidth, height: side))
            context.translateBy(x: CGFloat(frameWidth - side), y: 0)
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
        stopRequestedByApp = false
        startedAt = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.askToShrinkIfBig(triesLeft: 2) }
        answerStart(true)
        reportCapabilities()
        reportWindows()
        DispatchQueue.main.async { self.isFloating = true }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Lab.log("delegate failedToStart \(error)")
        answerStart(false)
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate willStop")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("delegate didStop")
        DispatchQueue.main.async { MainActor.assumeIsolated { WindowPill.shared.close() } }
        DispatchQueue.main.async { CharacterSwitch.shared.publish(false) }
        DispatchQueue.main.async { self.isFloating = false }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Lab.log("delegate restoreUserInterface")
        DispatchQueue.main.async {
            self.stopRequestedByApp = false
            MainActor.assumeIsolated { WindowPill.shared.close() }
            completionHandler(true)
        }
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
        DispatchQueue.main.async { ScreenTracker.shared.quiet(for: 1.5) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.publishShape() }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        Lab.log("delegate skip \(skipInterval.seconds)")
        completionHandler()
    }
}
