import SwiftUI

@main
struct PhoneUseApp: App {
    init() {
        Lab.log("launch")
        ChatNotice.shared.start()
        ChatNotice.shared.requestAccess()
        SelfTest.runIfAsked()
        #if DEBUG
        ClaudeAccount.takeTestPage(from: CommandLine.arguments)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            HomeScreen()
        }
    }
}
