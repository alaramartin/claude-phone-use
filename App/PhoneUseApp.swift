import SwiftUI
import WidgetKit

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        ControlCenter.shared.reloadAllControls()
        if UserDefaults.standard.bool(forKey: "labProbe") {
            WindowProbe.shared.start()
        }
        ScreenTracker.shared.start()
        LabRemote.start()
        ChatNotice.shared.start()
        FloatingCharacter.shared.arm()
        Task { @MainActor in CharacterSwitch.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            LabScreen()
        }
    }
}
