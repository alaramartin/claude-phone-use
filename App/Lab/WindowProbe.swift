import ObjectiveC
import UIKit

/// Watches every window the process owns. For windows the system creates for
/// Picture in Picture it logs touches that arrive, geometry in screen
/// coordinates, and any instance variable that changes while the window moves.
final class WindowProbe {
    static let shared = WindowProbe()

    private var watched: [UIWindow] = []
    private var last: [String: String] = [:]
    private var timer: Timer?

    func start() {
        Self.swizzleSendEvent()
        dlopen("/System/Library/PrivateFrameworks/Pegasus.framework/Pegasus", RTLD_NOW)
        Lab.shared.writeDump(Introspector.classDump(prefixes: ["PG", "AVPictureInPicture", "_UIHostedWindow"]))
        let center = NotificationCenter.default
        center.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? UIWindow else { return }
            self?.windowAppeared(window)
        }
        center.addObserver(forName: UIWindow.didBecomeHiddenNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? UIWindow else { return }
            Lab.log("window hidden \(Self.name(window))")
            self?.watched.removeAll { $0 === window }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    static func name(_ window: UIWindow) -> String {
        NSStringFromClass(type(of: window))
    }

    static func isSystemHosted(_ window: UIWindow) -> Bool {
        let name = name(window)
        return name.hasPrefix("PG") || name.contains("Hosted") || name.contains("PictureInPicture")
    }

    private func windowAppeared(_ window: UIWindow) {
        Lab.log("window visible \(Self.name(window)) frame=\(window.frame) level=\(window.windowLevel.rawValue) scene=\(window.windowScene.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        guard Self.isSystemHosted(window) else { return }
        watch(window)
    }

    private var forced: [ObjectIdentifier] = []

    static func isWatched(_ window: UIWindow) -> Bool {
        isSystemHosted(window) || shared.forced.contains(ObjectIdentifier(window))
    }

    func watch(_ window: UIWindow) {
        guard timer != nil, !watched.contains(where: { $0 === window }) else { return }
        watched.append(window)
        forced.append(ObjectIdentifier(window))
        Lab.log("watching \(Self.name(window)) frame=\(window.frame) hidden=\(window.isHidden)")

        let probe = TouchProbeView(frame: window.bounds)
        probe.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(probe)

        var chain: [String] = []
        var cls: AnyClass? = type(of: window)
        while let current = cls {
            chain.append(NSStringFromClass(current))
            cls = class_getSuperclass(current)
        }
        Lab.log("window class chain \(chain.joined(separator: " > "))")
        Lab.log("window root=\(window.rootViewController.map { NSStringFromClass(type(of: $0)) } ?? "nil") subviews=\(window.subviews.map { NSStringFromClass(type(of: $0)) })")
        if let context = PUTryValueForKey(window.layer, "context") {
            Lab.log("window layer context \(context)")
        }

    }

    private func poll() {
        guard !watched.isEmpty else { return }
        var roots: [(String, AnyObject)] = []
        var now: [String: String] = [:]

        for (index, window) in watched.enumerated() {
            let tag = "w\(index)"
            roots.append((tag, window))
            let screen = window.screen.coordinateSpace
            now["\(tag).frame"] = "\(window.frame)"
            now["\(tag).onScreen"] = "\(window.convert(window.bounds, to: screen))"
            now["\(tag).layerOrigin"] = "\(window.layer.convert(CGPoint.zero, to: nil))"
            now["\(tag).layerFrame"] = "\(window.layer.frame)"
            if let scene = window.windowScene {
                now["\(tag).sceneOnScreen"] = "\(scene.coordinateSpace.convert(window.bounds, to: screen))"
                if let fbs = PUTryValueForKey(scene, "_FBSScene") as AnyObject?,
                    let settings = PUTryValueForKey(fbs, "settings") as AnyObject?
                {
                    now["\(tag).sceneSettings"] = String(describing: settings)
                }
            }
        }
        if let controller = FloatingCharacter.shared.controller {
            roots.append(("pip", controller))
        }
        for (key, value) in Introspector.snapshot(roots: roots) {
            now[key] = value
        }

        for key in now.keys.sorted() where now[key] != last[key] {
            Lab.log("Δ \(key) = \(now[key] ?? "")")
        }
        for key in last.keys where now[key] == nil {
            Lab.log("Δ \(key) removed")
        }
        last = now
    }

    // MARK: Event tap

    private static func swizzleSendEvent() {
        guard
            let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
            let replacement = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.pu_sendEvent(_:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }
}

extension UIWindow {
    @objc fileprivate func pu_sendEvent(_ event: UIEvent) {
        if WindowProbe.isWatched(self) {
            let touches = event.allTouches ?? []
            let summary = touches.map { touch in
                "phase=\(touch.phase.rawValue) inWindow=\(touch.location(in: self)) raw=\(touch.location(in: nil))"
            }
            let display = screen.bounds.size
            let fingers = PUDisplayFractionsForEvent(event).map { value -> String in
                let fraction = value.cgPointValue
                return String(
                    format: "(%.1f, %.1f)", Double(fraction.x * display.width), Double(fraction.y * display.height))
            }
            Lab.log("sendEvent \(WindowProbe.name(self)) type=\(event.type.rawValue) \(summary) fingerOnDisplay=\(fingers)")
            if touches.contains(where: { $0.phase == .began || $0.phase == .ended || $0.phase == .cancelled }) {
                Lab.log("hardware \(PUDescribeHardwareEvent(event))")
            }
            if touches.contains(where: { $0.phase == .ended }), let finger = fingers.last {
                Lab.log("DROP \(finger)")
            }
        }
        pu_sendEvent(event)
    }
}

final class TouchProbeView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        Lab.log("probe hitTest \(point)")
        return self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { report("began", touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { report("moved", touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { report("ended", touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { report("cancelled", touches) }

    private func report(_ phase: String, _ touches: Set<UITouch>) {
        for touch in touches {
            Lab.log("probe touch \(phase) local=\(touch.location(in: self)) window=\(touch.location(in: nil))")
        }
    }
}
