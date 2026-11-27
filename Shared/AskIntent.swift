import AppIntents

/// The Control Center button's action: ask a question about what is on
/// screen. The system prompts for the question over the current app and
/// shows the answer the same way.
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude about this screen"
    static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Question", requestValueDialog: "Ask about this screen")
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = ScriptedReplies.reply(to: question)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}
