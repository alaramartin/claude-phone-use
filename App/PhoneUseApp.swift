import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        WindowProbe.shared.start()
        FloatingCharacter.shared.arm()
    }

    var body: some Scene {
        WindowGroup {
            LabScreen()
        }
    }
}
