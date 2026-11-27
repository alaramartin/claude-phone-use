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
    /// How long reading the screen may hold up the banner. If reading takes
    /// longer, the card reads the picture itself.
    static let readingLimit = 2.5

    /// Keeps the screenshot in `Documents/asks/`, reads the text on it and
    /// puts up the chat banner with both. Pulling the banner down opens the
    /// chat card, where the question is typed and answered.
    static func about(_ png: Data) async {
        guard let file = save(png) else {
            Lab.log("ask: screenshot could not be saved")
            return
        }
        let screenText: String?
        switch await ScreenReader.read(png, within: readingLimit) {
        case .text(let text, let seconds):
            Lab.log("ask: read \(text.count) characters in \(String(format: "%.2f", seconds)) s")
            screenText = text
        case .failed(let reason):
            Lab.log("ask: reading failed: \(reason)")
            screenText = nil
        case nil:
            Lab.log("ask: reading took too long, the card will read the picture")
            screenText = nil
        }
        ChatNotice.shared.show(screenshot: file, screenText: screenText)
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
