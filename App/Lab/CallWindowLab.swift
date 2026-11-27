import AVKit
import UIKit

/// Experiment: the floating window started the way a video call starts one,
/// with a view controller of the app's as its content. Logs what the system
/// gives that kind of window: its size, whether touches reach it, whether a
/// clear background shows the app underneath, and whether it can go micro.
final class CallWindowLab: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = CallWindowLab()

    private var controller: AVPictureInPictureController?
    private var content: AVPictureInPictureVideoCallViewController?

    private var proxy: AnyObject? {
        guard let controller, let adapter = PUTryValueForKey(controller, "platformAdapter") as AnyObject? else { return nil }
        return PUTryValueForKey(adapter, "pegasusProxy") as AnyObject?
    }

    func start(side: CGFloat = 80, clear: Bool = true) {
        guard
            let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
            let sourceView = window.rootViewController?.view
        else {
            Lab.log("call window: no source view")
            return
        }
        // Only one floating window can be up, and the usual one starts itself
        // when the app goes to the background.
        FloatingCharacter.shared.controller?.canStartPictureInPictureAutomaticallyFromInline = false
        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = CGSize(width: side, height: side)
        content.view.backgroundColor = clear ? .clear : UIColor(cgColor: Mascot.tileColor)
        content.view.isOpaque = !clear

        let character = CharacterView(frame: content.view.bounds)
        character.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        character.showsTile = false
        content.view.addSubview(character)

        let probe = TouchProbeView(frame: content.view.bounds)
        probe.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.view.addSubview(probe)

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView, contentViewController: content)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        if controller.responds(to: NSSelectorFromString("setControlsStyle:")) {
            controller.setValue(2, forKey: "controlsStyle")
        }
        self.content = content
        self.controller = controller
        Lab.log("call window: made, possible=\(controller.isPictureInPicturePossible)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            Lab.log("call window: starting, possible=\(controller.isPictureInPicturePossible)")
            controller.startPictureInPicture()
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    func report() {
        guard let proxy else {
            Lab.log("call window: no proxy")
            return
        }
        for key in ["_hostedWindow", "_contentWindow", "_viewController"] {
            let value = Introspector.ivar(named: key, of: proxy)
            Lab.log("call window: \(key) = \(value.map { String(describing: $0).prefix(160) } ?? "nil")")
        }
        Lab.log("call window: micro capable=\(PUReadBool(proxy, "_canBeShownInMicroPIPMode")) view size=\(content?.view.bounds.size ?? .zero) window=\(content?.view.window.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("call window: started")
        report()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Lab.log("call window: failed to start: \(error)")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Lab.log("call window: stopped")
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Lab.log("call window: asked to restore the app")
        completionHandler(true)
    }
}
