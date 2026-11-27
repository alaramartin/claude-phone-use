import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        WindowProbe.shared.start()
        ScreenTracker.shared.start()
        AskPrompt.shared.start()
        FloatingCharacter.shared.arm()
        Task { @MainActor in CharacterSwitch.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            LabScreen()
        }
    }
}
