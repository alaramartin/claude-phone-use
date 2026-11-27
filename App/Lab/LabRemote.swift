import UIKit

/// Lets a script on the Mac drive the app.
///
/// In the simulator, a numbered command:
/// `xcrun simctl spawn <device> notifyutil -s dev.alara.phoneuse.lab <n> -p dev.alara.phoneuse.lab`
///
/// On the phone, a named one:
/// `xcrun devicectl device notification post --device <id> --name dev.alara.phoneuse.lab.chat`
enum LabRemote {
    private static var receiver: ScreenLink.Receiver?
    private static var named: [ScreenLink.Receiver] = []

    static func start() {
        named = [
            ScreenLink.Receiver(channel: "dev.alara.phoneuse.lab.chat") { _ in
                Lab.log("lab remote chat")
                ChatNotice.shared.show()
            },
            ScreenLink.Receiver(channel: "dev.alara.phoneuse.lab.pill") { _ in
                Lab.log("lab remote pill")
                Task { @MainActor in WindowPill.shared.toggle(at: nil, reason: "lab remote") }
            },
            ScreenLink.Receiver(channel: "dev.alara.phoneuse.lab.float") { _ in
                Lab.log("lab remote float")
                Task { @MainActor in _ = await FloatingCharacter.shared.floatAndWait() }
            },
        ]
        receiver = ScreenLink.Receiver(channel: "dev.alara.phoneuse.lab") { value in
            Lab.log("lab remote \(value)")
            switch value {
            case 10, 11, 12: FloatingCharacter.shared.controlsStyle = Int(value) - 10
            case 20: FloatingCharacter.shared.clearSystemControls()
            case 70: MicroLab.report()
            case 71: MicroLab.claim(contentType: 1)
            case 72: MicroLab.claim(contentType: 2)
            case 73: MicroLab.claim(contentType: 3)
            case 74: MicroLab.start()
            case 75: MicroLab.sweep()
            case 76: BundleSpoof.pretendToBeFaceTime(); MicroLab.report()
            case 60: CallWindowLab.shared.start(side: 80, clear: true)
            case 61: CallWindowLab.shared.start(side: 80, clear: false)
            case 62: CallWindowLab.shared.report()
            case 63: CallWindowLab.shared.stop()
            case 50: ChatNotice.shared.show()
            case 51: ChatNotice.shared.showOther()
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
