import AppIntents

/// Lists the ask actions in the Shortcuts app.
struct AskShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskIntent(),
            phrases: ["Ask \(.applicationName)"],
            shortTitle: "Ask Claude",
            systemImageName: "questionmark.bubble"
        )
        AppShortcut(
            intent: AskAboutScreenIntent(),
            phrases: ["Ask \(.applicationName) about a screenshot"],
            shortTitle: "Ask about a screenshot",
            systemImageName: "camera.viewfinder"
        )
    }
}
