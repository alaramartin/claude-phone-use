import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        ChatNotice.shared.start()
        ChatNotice.shared.requestAccess()
    }

    var body: some Scene {
        WindowGroup {
            HomeScreen()
        }
    }
}
