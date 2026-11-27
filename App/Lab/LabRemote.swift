import UIKit

/// Lets a script on the Mac drive the app in the simulator:
/// `xcrun simctl spawn <device> notifyutil -s dev.alara.phoneuse.lab <n> -p dev.alara.phoneuse.lab`
enum LabRemote {
    private static var receiver: ScreenLink.Receiver?

    static func start() {
        receiver = ScreenLink.Receiver(channel: "dev.alara.phoneuse.lab") { value in
            Lab.log("lab remote \(value)")
            switch value {
            case 10, 11, 12: FloatingCharacter.shared.controlsStyle = Int(value) - 10
            case 20: FloatingCharacter.shared.clearSystemControls()
            case 41:
                if let scene = UIApplication.shared.connectedScenes.first {
                    PURequestKeyboardFocus(scene) { Lab.log("main scene keyboard focus \($0)") }
                }
            case 30: Task { @MainActor in WindowPill.shared.toggle(at: nil, reason: "lab remote") }
            default: break
            }
        }
    }
}
