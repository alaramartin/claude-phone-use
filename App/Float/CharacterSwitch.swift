import UIKit
import WidgetKit

/// Turns the character on and off for the Control Center switch.
@MainActor
final class CharacterSwitch {
    static let shared = CharacterSwitch()

    private let off = ScreenLink.Sender(channel: ScreenLink.offChannel)

    func start() {
        SwitchHook.log = { Lab.log($0) }
        SwitchHook.turn = { on in await CharacterSwitch.shared.turn(on) }
        SwitchHook.turnOnInForeground = { await CharacterSwitch.shared.turnOnInForeground() }
        publish(FloatingCharacter.shared.isActive)
    }

    /// Records the state and refreshes the Control Center button.
    func publish(_ on: Bool) {
        SwitchState.set(on)
        ControlCenter.shared.reloadControls(ofKind: SwitchState.controlKind)
    }

    private func turn(_ on: Bool) async -> Bool {
        let character = FloatingCharacter.shared
        guard on else {
            character.dismiss()
            off.send(UInt64(Date().timeIntervalSince1970))
            publish(false)
            return true
        }
        if character.isActive { return true }
        Lab.log("switch: starting, app state=\(UIApplication.shared.applicationState.rawValue)")
        return await character.floatAndWait()
    }

    private func turnOnInForeground() async -> Bool {
        for _ in 0..<40 where UIApplication.shared.applicationState != .active {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        return await FloatingCharacter.shared.floatAndWait()
    }
}
