import AppIntents
import Foundation
import notify

/// Whether the character is switched on, readable from the app and from the
/// Control Center control.
enum SwitchState {
    static let channel = "dev.alara.phoneuse.on"
    static let controlKind = "dev.alara.phoneuse.character"

    static var isOn: Bool {
        var token: Int32 = 0
        guard notify_register_check(channel, &token) == 0 else { return false }
        defer { notify_cancel(token) }
        var value: UInt64 = 0
        notify_get_state(token, &value)
        return value == 1
    }

    static func set(_ on: Bool) {
        ScreenLink.Sender(channel: channel).send(on ? 1 : 0)
    }
}

/// What the app does when the switch is flipped. The app fills these in when
/// it launches.
enum SwitchHook {
    /// Turns the character on or off. Returns false when turning on needs
    /// the app on screen.
    nonisolated(unsafe) static var turn: ((Bool) async -> Bool)?
    /// Turns the character on once the app is on screen.
    nonisolated(unsafe) static var turnOnInForeground: (() async -> Bool)?
    nonisolated(unsafe) static var log: ((String) -> Void)?
}

/// The Control Center switch's action.
struct ToggleCharacterIntent: SetValueIntent, AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Turn Claude on or off"
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        guard let turn = SwitchHook.turn else {
            SwitchState.set(value)
            return .result()
        }
        SwitchHook.log?("switch flipped to \(value)")
        if await turn(value) || !value {
            return .result()
        }
        SwitchHook.log?("switch: turning on needs the app on screen")
        try await continueInForeground(alwaysConfirm: false)
        let started = await SwitchHook.turnOnInForeground?() ?? false
        SwitchHook.log?("switch: started on screen=\(started)")
        return .result()
    }
}
