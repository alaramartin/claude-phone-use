import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        ChatNotice.shared.start()
        ChatNotice.shared.requestAccess()
        SelfTest.runIfAsked()
    }

    var body: some Scene {
        WindowGroup {
            HomeScreen()
        }
    }
}
