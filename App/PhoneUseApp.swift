import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        if UserDefaults.standard.bool(forKey: "labProbe") {
            WindowProbe.shared.start()
        }
        ScreenTracker.shared.start()
        FloatingCharacter.shared.arm()
        Task { @MainActor in CharacterSwitch.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            RootScreen()
        }
    }
}

/// The pill while it is open, the lab otherwise.
struct RootScreen: View {
    @ObservedObject private var stage = Stage.shared

    var body: some View {
        if stage.isOpen {
            StageScreen()
        } else {
            LabScreen()
        }
    }
}
