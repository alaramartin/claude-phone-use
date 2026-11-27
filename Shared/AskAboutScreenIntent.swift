import AppIntents
import Foundation

/// What the app does when a screenshot comes in to be asked about. The app
/// fills this in when it launches.
enum AskHook {
    /// Puts up the chat banner, which expands into the chat card, with the
    /// screenshot that was just saved.
    nonisolated(unsafe) static var showChat: ((URL) -> Void)?
    nonisolated(unsafe) static var log: ((String) -> Void)?
}

/// The Shortcuts action: takes a screenshot from an earlier action, keeps it
/// in `Documents/asks/` of whichever process runs the intent, and puts up
/// the chat banner with the screenshot attached. Pulling the banner down opens
/// the chat card, where the question is typed and answered.
struct AskAboutScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude about a screenshot"
    static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Screenshot", supportedContentTypes: [.image], inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile

    func perform() async throws -> some IntentResult {
        guard let file = save(screenshot.data) else {
            AskHook.log?("ask: screenshot could not be saved")
            return .result()
        }
        if let showChat = AskHook.showChat {
            showChat(file)
        } else {
            AskHook.log?("ask: no chat in this process")
        }
        return .result()
    }

    private func save(_ data: Data) -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let folder = docs.appendingPathComponent("asks", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let file = folder.appendingPathComponent("\(stamp).png")
        do {
            try data.write(to: file)
        } catch {
            return nil
        }
        AskHook.log?("ask: screenshot saved as \(file.lastPathComponent)")
        return file
    }
}
