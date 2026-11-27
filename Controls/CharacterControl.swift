import AppIntents
import SwiftUI
import WidgetKit

@main
struct PhoneUseControls: WidgetBundle {
    var body: some Widget {
        CharacterControl()
    }
}

/// The round Control Center button. Pressing it asks a question about what
/// is on screen.
struct CharacterControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.alara.phoneuse.ask") {
            ControlWidgetButton(action: AskIntent()) {
                Label("Ask Claude", image: "character")
            }
        }
        .displayName("Ask Claude")
        .description("Ask a question about what's on screen.")
    }
}
