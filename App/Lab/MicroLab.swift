import UIKit

/// Experiment: ask the system for the micro floating window, the small tile
/// that normally rides beside another Picture in Picture. The checks for it
/// are in the app's own process: the proxy reports a call, and the playback
/// state says it supports micro. This sets both and reads back whether the
/// system will then show it, and tries to.
enum MicroLab {
    private static var proxy: AnyObject? {
        guard let controller = FloatingCharacter.shared.controller,
            let adapter = PUTryValueForKey(controller, "platformAdapter") as AnyObject?
        else { return nil }
        return PUTryValueForKey(adapter, "pegasusProxy") as AnyObject?
    }

    private static var playbackState: AnyObject? {
        proxy.flatMap { Introspector.ivar(named: "_playbackState", of: $0) }
    }

    static func report() {
        guard let proxy else {
            Lab.log("micro: no proxy")
            return
        }
        let state = playbackState
        Lab.log("micro: inCall=\(PUReadBool(proxy, "_isInCallService")) canMicro=\(PUReadBool(proxy, "_canBeShownInMicroPIPMode")) contentType=\(number(state, "contentType")) supportsMicro=\(state.map { PUReadBool($0, "supportsMicroPIP") } ?? false)")
    }

    /// Sets the playback state's content type and micro support, then reports.
    static func claim(contentType: Int) {
        guard let proxy, let state = playbackState else {
            Lab.log("micro: no playback state")
            return
        }
        PUSendInteger(state, "setContentType:", contentType)
        // The values live in a dictionary; set the micro key there too.
        if let dictionary = PUTryValueForKey(state, "mutableDictionary") as? NSMutableDictionary {
            dictionary["supportsMicroPIP"] = true
            dictionary["SupportsMicroPIP"] = true
        }
        PUSendBool(state, "setSupportsMicroPIP:", true)
        PUTry { proxy.perform(NSSelectorFromString("_updatePlaybackStateContentTypeIfNeeded")) }
        Lab.log("micro: claimed contentType=\(contentType)")
        report()
    }

    /// Tries every content type and reports which one the system reads as a
    /// call, which is what turns the micro window on.
    static func sweep() {
        guard let proxy, let state = playbackState else { return }
        for value in 0...9 {
            PUSendInteger(state, "setContentType:", value)
            PUTry { proxy.perform(NSSelectorFromString("_updatePlaybackStateContentTypeIfNeeded")) }
            Lab.log("micro sweep: contentType=\(value) inCall=\(PUReadBool(proxy, "_isInCallService")) canMicro=\(PUReadBool(proxy, "_canBeShownInMicroPIPMode")) supportsMicro=\(PUReadBool(state, "supportsMicroPIP"))")
        }
    }

    /// Asks the system to show the micro window now.
    static func start() {
        guard let proxy else { return }
        let scene = Introspector.ivar(named: "_sceneSessionPersistentIdentifier", of: proxy) as? String
        let sent = PUSendObject(
            FloatingCharacter.shared.controller as AnyObject?,
            "startMicroPIPIfPossibleForVideoCallWithScenePersistenceIdentifier:", scene as NSString?)
        Lab.log("micro: start asked, scene=\(scene ?? "nil") sent=\(sent)")
        if let controller = findMicroController() {
            let ok = PUTry { _ = controller.perform(NSSelectorFromString("startMicroPIPIfPossibleForVideoCallWithScenePersistenceIdentifier:"), with: scene) }
            Lab.log("micro: controller start ok=\(ok)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { report() }
    }

    private static func findMicroController() -> NSObject? {
        guard let controller = FloatingCharacter.shared.controller else { return nil }
        return Introspector.find(className: "PGPictureInPictureController", from: controller) as? NSObject
    }

    private static func number(_ object: AnyObject?, _ key: String) -> String {
        guard let object, let value = PUTryValueForKey(object, key) else { return "nil" }
        return "\(value)"
    }
}
