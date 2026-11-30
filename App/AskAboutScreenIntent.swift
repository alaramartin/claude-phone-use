import AppIntents
import Foundation

/// The Shortcuts action: takes the screenshot from the action before it and
/// raises the chat banner for it.
struct AskAboutScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude about a screenshot"
    static var supportedModes: IntentModes { [.background] }

    @Parameter(title: "Screenshot", supportedContentTypes: [.image], inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile

    func perform() async throws -> some IntentResult {
        await Ask.about(screenshot.data)
        return .result()
    }
}

/// Turns a screenshot into a chat banner.
enum Ask {
    /// The longest the app spends reading one screen.
    static let readingLimit = 10.0

    /// Keeps the screenshot in `Documents/asks/` and puts up the chat banner
    /// with it at once. Then reads the text on it and hands the text to the
    /// chat card through the keychain. Returns when the text is handed over,
    /// so the Shortcuts action keeps the app running until then.
    static func about(_ png: Data) async {
        guard let file = save(png) else {
            Lab.log("ask: screenshot could not be saved")
            return
        }
        let askID = UUID().uuidString
        ChatNotice.shared.show(screenshot: file, askID: askID)
        await MainActor.run { DoItRunner.shared.stayAwakeForCard() }
        switch await ScreenReader.read(png, within: readingLimit) {
        case .text(let text, let seconds):
            let status = ScreenDrop.put(text, for: askID)
            Lab.log("ask: read \(text.count) characters in \(String(format: "%.2f", seconds)) s, handed over with status \(status)")
        case .failed(let reason):
            Lab.log("ask: reading failed: \(reason)")
        case nil:
            Lab.log("ask: reading took longer than \(readingLimit) s")
        }
    }

    private static func save(_ data: Data) -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let folder = docs.appendingPathComponent("asks", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).png")
        do {
            try data.write(to: file)
        } catch {
            return nil
        }
        Lab.log("ask: screenshot saved as \(file.lastPathComponent)")
        return file
    }
}
