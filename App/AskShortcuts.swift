import AppIntents

/// Lists the ask action in the Shortcuts app.
struct AskShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskAboutScreenIntent(),
            phrases: ["Ask \(.applicationName) about a screenshot"],
            shortTitle: "Ask about a screenshot",
            systemImageName: "camera.viewfinder"
        )
    }
}
