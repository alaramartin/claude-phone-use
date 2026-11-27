import AppIntents
import Foundation

/// What the app does when a screenshot comes in to be asked about. The app
/// fills this in when it launches.
enum AskHook {
    /// Puts up the chat banner, which expands into the chat card.
    nonisolated(unsafe) static var showChat: (() -> Void)?
    nonisolated(unsafe) static var log: ((String) -> Void)?
}

/// The Shortcuts action: takes a screenshot from an earlier action, keeps it
/// in `Documents/asks/` of whichever process runs the intent, and puts up
/// the chat banner. Pulling the banner down opens the chat card, where the
/// question is typed and answered.
struct AskAboutScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude about a screenshot"
    static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Screenshot", supportedContentTypes: [.image], inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile

    func perform() async throws -> some IntentResult {
        save(screenshot.data)
        if let showChat = AskHook.showChat {
            showChat()
        } else {
            AskHook.log?("ask: no chat in this process")
        }
        return .result()
    }

    private func save(_ data: Data) {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = docs.appendingPathComponent("asks", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let file = folder.appendingPathComponent("\(stamp).png")
        try? data.write(to: file)
        AskHook.log?("ask: screenshot saved as \(file.lastPathComponent)")
    }
}
