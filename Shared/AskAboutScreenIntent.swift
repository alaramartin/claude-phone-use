import AppIntents
import Foundation

/// The Shortcuts action: takes a screenshot from an earlier action, keeps it
/// in `Documents/asks/` of whichever process runs the intent, and answers a
/// question about it.
struct AskAboutScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude about a screenshot"
    static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Screenshot", supportedContentTypes: [.image], inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile

    @Parameter(title: "Question", requestValueDialog: "Ask about this screen")
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        save(screenshot.data)
        let answer = ScriptedReplies.reply(to: question)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }

    private func save(_ data: Data) {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = docs.appendingPathComponent("asks", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        try? data.write(to: folder.appendingPathComponent("\(stamp).png"))
    }
}
