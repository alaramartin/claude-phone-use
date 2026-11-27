import Foundation
import FoundationModels

/// Answers questions about one screenshot. It reads the text on the screen
/// once, then answers each question with Apple's on-device model, keeping one
/// conversation so follow-up questions build on the earlier ones.
final class Brain: @unchecked Sendable {
    static let instructions = """
        You answer questions about what is on the user's phone screen. The text recognized on the screen \
        is given in the first message. Answer in at most three short sentences, plainly. If the screen \
        text does not contain the answer, say so.
        """

    /// Where the screen text came from, or why there is none.
    enum Screen {
        /// Read before the card opened and handed over with the notification.
        case given(String)
        /// Read here from the picture, taking `seconds`.
        case recognized(String, seconds: Double)
        case noPicture
        case failed(String)
    }

    private let screen: Task<Screen, Never>
    private var session: LanguageModelSession?
    private var sentScreen = false
    private let log: (String) -> Void

    /// Uses `screenText` when it is given. Otherwise starts reading the text
    /// in the picture at `imageURL` straight away, off the main thread.
    init(screenText: String?, imageURL: URL?, log: @escaping (String) -> Void = { _ in }) {
        self.log = log
        if let screenText {
            screen = Task { .given(screenText) }
            return
        }
        let data = imageURL.flatMap(Self.read)
        screen = Task.detached(priority: .userInitiated) {
            guard let data else { return .noPicture }
            switch ScreenReader.read(data) {
            case .text(let text, let seconds): return .recognized(text, seconds: seconds)
            case .failed(let reason): return .failed(reason)
            }
        }
    }

    /// Whether Apple's on-device model can answer, in plain words.
    static var modelStatus: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "Apple's on-device model is ready"
        case .unavailable(.deviceNotEligible): return "this device can't run Apple's model"
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is turned off"
        case .unavailable(.modelNotReady): return "Apple's model is still downloading"
        default: return "Apple's model isn't available"
        }
    }

    /// The model's state, in words, for the log.
    static var modelState: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "available"
        case .unavailable(let reason): return "unavailable (\(reason))"
        }
    }

    /// The recognized screen, waiting for the recognition if it is still
    /// running.
    func readScreen() async -> Screen {
        await screen.value
    }

    /// Answers `question`. `partial` gets the reply so far while it is being
    /// written, on the main thread. The returned string is the whole reply.
    func ask(_ question: String, partial: @escaping @MainActor (String) -> Void) async -> String {
        let screenText: String
        switch await screen.value {
        case .given(let text), .recognized(let text, _): screenText = text
        case .noPicture: screenText = ""
        case .failed(let reason): return "I couldn't read the screen: \(reason)"
        }

        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return Self.withoutModel(screenText)
        }
        do {
            return try await answer(question, screenText: screenText, partial: partial)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            log("brain: conversation too long, starting it again")
            session = nil
            sentScreen = false
            do {
                return try await answer(question, screenText: screenText, partial: partial)
            } catch {
                return Self.words(for: error)
            }
        } catch {
            return Self.words(for: error)
        }
    }

    private func answer(
        _ question: String, screenText: String, partial: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let session = self.session ?? LanguageModelSession(instructions: Self.instructions)
        self.session = session
        let prompt: String
        if sentScreen {
            prompt = question
        } else {
            let shown = screenText.isEmpty ? "(no text was found on the screen)" : screenText
            prompt = "Text on the screen:\n\(shown)\n\nQuestion: \(question)"
        }
        var reply = ""
        for try await snapshot in session.streamResponse(to: prompt) {
            reply = snapshot.content
            let sofar = reply
            await partial(sofar)
        }
        sentScreen = true
        return reply
    }

    private static func read(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    private static func withoutModel(_ screenText: String) -> String {
        let why = modelStatus
        guard !screenText.isEmpty else {
            return "I can't answer yet: \(why), and I found no text on the screen."
        }
        let flat = screenText.replacingOccurrences(of: "\n", with: " ")
        let start = flat.count > 200 ? String(flat.prefix(200)) + "…" : flat
        return "I can read the screen but can't answer yet: \(why). The screen says: \(start)"
    }

    private static func words(for error: Error) -> String {
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: return "I can't help with that one."
            case .unsupportedLanguageOrLocale: return "I can't answer in this language yet."
            case .rateLimited, .concurrentRequests: return "I'm busy for a moment. Ask again in a few seconds."
            case .assetsUnavailable: return "Apple's model isn't ready on this device yet."
            case .exceededContextWindowSize: return "That's more than I can hold at once. Close this and ask again."
            default: break
            }
        }
        return "Something went wrong: \(error.localizedDescription)"
    }
}
