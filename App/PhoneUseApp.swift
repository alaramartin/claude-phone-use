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
        ChatNotice.shared.requestAccess()
        AskHook.log = { Lab.log($0) }
        AskHook.showChat = { ChatNotice.shared.show(screenshot: $0) }
        FloatingCharacter.shared.arm()
        Task { @MainActor in CharacterSwitch.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            LabScreen()
        }
    }
}
