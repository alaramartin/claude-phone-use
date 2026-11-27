import AppIntents
import SwiftUI
import WidgetKit

@main
struct PhoneUseControls: WidgetBundle {
    var body: some Widget {
        CharacterControl()
    }
}

/// The round Control Center button that turns the character on and off.
struct CharacterControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: SwitchState.controlKind, provider: Provider()) { isOn in
            ControlWidgetToggle("Claude", isOn: isOn, action: ToggleCharacterIntent()) { on in
                Label(on ? "On" : "Off", image: "character")
            }
            .tint(Color(red: 0.851, green: 0.467, blue: 0.341))
        }
        .displayName("Claude")
        .description("Shows the character over whatever app is open.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            SwitchState.isOn
        }
    }
}
