import Foundation
import FoundationModels

/// Answers questions about one screenshot with Apple's on-device model. It
/// gets the text on the screen once, then keeps the conversation so that
/// follow-up questions are about what was just discussed.
final class Brain: @unchecked Sendable {
    static let instructions = """
        You answer questions about what is on the user's phone screen. The text recognized on the screen \
        is given in the first message. Answer in at most three short sentences, plainly.
        Follow-up questions such as "what is that", "tell me more" or "why" are about the thing discussed \
        in the previous answer. Answer them about that thing.
        When the screen text is enough, answer from it. When it is not, answer from general knowledge and \
        say that this part is not on the screen. If you don't know, say so.
        """

    /// The model with the guardrails for working on text the user supplies,
    /// which here is the text of their own screen.
    static let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)

    /// How long the card waits for the app to hand over the screen text
    /// before reading the picture itself.
    static let handoverLimit: TimeInterval = 2.5

    /// Where the screen text came from, or why there is none.
    enum Screen {
        /// Read by the app and handed over after `waited` seconds.
        case handed(String, waited: Double)
        /// Read here from the picture, taking `seconds`.
        case recognized(String, seconds: Double)
        case noPicture
        case failed(String)
    }

    private struct Turn {
        let question: String
        let answer: String
    }

    private let screen: Task<Screen, Never>
    private var session: LanguageModelSession
    /// Whether `session` has had no prompt yet, so the next prompt starts
    /// with the screen text.
    private var sessionIsNew = true
    private var turns: [Turn] = []
    private let log: (String) -> Void

    /// Waits up to `handoverLimit` for the app to hand over the text for
    /// `askID`. If it doesn't arrive, reads the text in the picture at
    /// `imageURL`, off the main thread. The session for the first question
    /// is made here and warmed up straight away, then warmed again with the
    /// screen text once that is known.
    init(askID: String?, imageURL: URL?, log: @escaping (String) -> Void = { _ in }) {
        self.log = log
        let session = LanguageModelSession(model: Self.model, instructions: Self.instructions)
        self.session = session
        Task.detached(priority: .userInitiated) {
            guard case .available = Self.model.availability else { return }
            session.prewarm()
            log("brain: warming up the model")
        }
        screen = Task.detached(priority: .userInitiated) {
            let start = Date()
            let screen: Screen
            if let askID, let text = await ScreenDrop.wait(for: askID, limit: Self.handoverLimit) {
                screen = .handed(text, waited: Date().timeIntervalSince(start))
            } else if let data = imageURL.flatMap(Self.read) {
                switch ScreenReader.read(data) {
                case .text(let text, let seconds): screen = .recognized(text, seconds: seconds)
                case .failed(let reason): screen = .failed(reason)
                }
            } else {
                screen = .noPicture
            }
            switch screen {
            case .handed(let text, _), .recognized(let text, _):
                if case .available = Self.model.availability {
                    session.prewarm(promptPrefix: Prompt(Self.screenPart(text)))
                    log("brain: warming up the model with the screen text")
                }
            case .noPicture, .failed: break
            }
            return screen
        }
    }

    /// Whether Apple's on-device model can answer, in plain words.
    static var modelStatus: String {
        switch model.availability {
        case .available: return "Apple's on-device model is ready"
        case .unavailable(.deviceNotEligible): return "this device can't run Apple's model"
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is turned off"
        case .unavailable(.modelNotReady): return "Apple's model is still downloading"
        default: return "Apple's model isn't available"
        }
    }

    /// The model's state, in words, for the log.
    static var modelState: String {
        switch model.availability {
        case .available: return "available"
        case .unavailable(let reason): return "unavailable (\(reason))"
        }
    }

    /// The screen text, waiting for it if it isn't there yet.
    func readScreen() async -> Screen {
        await screen.value
    }

    /// What `ask` returns: the text to show, and whether it is the model's
    /// answer rather than a message about why there is none.
    struct Reply {
        let text: String
        let fromModel: Bool
    }

    /// Answers `question`. `partial` gets the reply so far while it is being
    /// written, on the main thread. The returned reply is the whole of it.
    func ask(_ question: String, partial: @escaping @MainActor (String) -> Void) async -> Reply {
        let screenText: String
        switch await screen.value {
        case .handed(let text, _), .recognized(let text, _): screenText = text
        case .noPicture: screenText = ""
        case .failed(let reason): return Reply(text: "I couldn't read the screen: \(reason)", fromModel: false)
        }

        guard case .available = Self.model.availability else {
            return Reply(text: Self.withoutModel(screenText), fromModel: false)
        }
        let reply: String
        do {
            reply = try await answer(question, screenText: screenText, fresh: false, partial: partial)
        } catch {
            log("brain: turn failed (\(Self.name(of: error))), trying again in a fresh session")
            do {
                reply = try await answer(question, screenText: screenText, fresh: true, partial: partial)
            } catch {
                log("brain: fresh session failed too (\(Self.name(of: error)))")
                return Reply(text: Self.words(for: error), fromModel: false)
            }
        }
        turns.append(Turn(question: question, answer: reply))
        return Reply(text: reply, fromModel: true)
    }

    /// Asks the model. The first question in a session carries the screen
    /// text. A follow-up carries the previous question and answer, so it reads
    /// on its own even if the model loses track of the transcript. A fresh
    /// session starts over with the screen text and the whole conversation.
    private func answer(
        _ question: String, screenText: String, fresh: Bool, partial: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        if fresh {
            session = LanguageModelSession(model: Self.model, instructions: Self.instructions)
            sessionIsNew = true
        }
        let isNew = sessionIsNew
        sessionIsNew = false
        let session = self.session

        var prompt = ""
        if isNew {
            prompt += Self.screenPart(screenText)
            let earlier = turns.map { "Question: \($0.question)\nAnswer: \($0.answer)" }
            if !earlier.isEmpty {
                prompt += "Conversation so far:\n\(earlier.joined(separator: "\n\n"))\n\n"
            }
        } else if let last = turns.last {
            prompt += "Previous question: \(last.question)\nYour answer: \(last.answer)\n\n"
        }
        prompt += turns.isEmpty ? "Question: \(question)" : "Follow-up question: \(question)"

        var reply = ""
        for try await snapshot in session.streamResponse(to: prompt) {
            reply = snapshot.content
            let sofar = reply
            await partial(sofar)
        }
        return reply
    }

    /// How a session's first prompt begins. The warm-up uses the same text
    /// as its prefix.
    private static func screenPart(_ screenText: String) -> String {
        let shown = screenText.isEmpty ? "(no text was found on the screen)" : screenText
        return "Text on the screen:\n\(shown)\n\n"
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

    /// The error's case, for the log.
    private static func name(of error: Error) -> String {
        guard let error = error as? LanguageModelSession.GenerationError else { return "\(error)" }
        switch error {
        case .guardrailViolation(let context): return "guardrail: \(context.debugDescription)"
        case .refusal(_, let context): return "refusal: \(context.debugDescription)"
        case .exceededContextWindowSize: return "context window"
        default: return "\(error)"
        }
    }

    private static func words(for error: Error) -> String {
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation: return "Apple's model won't answer that one."
            case .refusal: return "Apple's model declined to answer that one."
            case .unsupportedLanguageOrLocale: return "I can't answer in this language yet."
            case .rateLimited, .concurrentRequests: return "I'm busy for a moment. Ask again in a few seconds."
            case .assetsUnavailable: return "Apple's model isn't ready on this device yet."
            case .exceededContextWindowSize: return "That's more than I can hold at once. Close this and ask again."
            default: return "Apple's model couldn't answer just now. Try again in a moment."
            }
        }
        return "Something went wrong: \(error.localizedDescription)"
    }
}
