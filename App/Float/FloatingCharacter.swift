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
    private var frameWidth = 240
    private weak var content: FloatingContentView?
    private var messageTimer: Timer?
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
        controller.canStartPictureInPictureAutomaticallyFromInline = true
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

    /// Asks the system to close the floating window and bring the app on
    /// screen, the way a tap on the window does.
    func summonApp() {
        guard let proxy else {
            Lab.log("summon: no window manager")
            return
        }
        let sent = PUSendBool(proxy, "stopPictureInPictureAndRestoreUserInterface:", true)
        Lab.log("summon requested, sent=\(sent) app state=\(UIApplication.shared.applicationState.rawValue)")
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

    /// Shows a reply beside the character. The floating window widens to fit
    /// it and returns to a square afterwards.
    func say(_ message: String, for seconds: TimeInterval = 12) {
        DispatchQueue.main.async {
            self.content?.message = message
            self.setFrameWidth(self.side * 3)
            self.messageTimer?.invalidate()
            self.messageTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.content?.message = nil
                self.setFrameWidth(self.side)
            }
        }
    }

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

    /// Shows the part of the display the floating window covers, behind the
    /// character. Nil brings back the cream tile.
    func showUnder(_ image: UIImage?) {
        content?.under = image
    }

    /// Closes the floating window and starts it again half a second later.
    /// The screen broadcast uses the gap to see what was behind the window.
    func blink() {
        guard isActive else { return }
        Lab.log("blink: closing the window for a moment")
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            _ = await self.floatAndWait()
        }
    }

    private func setFrameWidth(_ width: Int) {
        renderQueue.async {
            guard self.frameWidth != width else { return }
            self.frameWidth = width
            self.pool = nil
            self.frameRatio = width / self.side
            DispatchQueue.main.async { self.publishShape() }
            Lab.log("frame size \(width)x\(self.side)")
        }
    }

    private var contentWindow: UIWindow? {
        proxy.flatMap { Introspector.ivar(named: "_contentWindow", of: $0) as? UIWindow }
    }

    /// Removes every opaque backing from the floating window so only the
    /// character's own pixels are drawn.
    func setTransparent(_ transparent: Bool) {
        guard let window = contentWindow else {
            Lab.log("transparent: no floating window")
            return
        }
        func describe(_ view: UIView, _ depth: Int) {
            Lab.log("tree \(String(repeating: "  ", count: depth))\(NSStringFromClass(type(of: view))) \(view.frame) opaque=\(view.isOpaque) bg=\(view.backgroundColor.map { "\($0)" } ?? "nil") layer=\(NSStringFromClass(type(of: view.layer)))")
            view.subviews.forEach { describe($0, depth + 1) }
        }
        describe(window, 0)
        func clear(_ view: UIView) {
            if view is FloatingContentView { return }
            if view is TouchProbeView { return }
            view.isOpaque = !transparent
            view.backgroundColor = transparent ? .clear : .black
            view.layer.isOpaque = !transparent
            if view.layer is AVSampleBufferDisplayLayer || NSStringFromClass(type(of: view.layer)).contains("Video") {
                view.layer.opacity = transparent ? 0 : 1
            }
            view.subviews.forEach(clear)
        }
        clear(window)
        Lab.log("transparent=\(transparent)")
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
        DispatchQueue.main.async { CharacterSwitch.shared.publish(false) }
        DispatchQueue.main.async { self.isFloating = false }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Lab.log("delegate restoreUserInterface")
        DispatchQueue.main.async {
            if self.stopRequestedByApp {
                self.stopRequestedByApp = false
            } else {
                MainActor.assumeIsolated { Stage.shared.open() }
            }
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
