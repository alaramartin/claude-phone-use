import Foundation
import FoundationModels
import Vision

/// Answers questions about one screenshot. It reads the text on the screen
/// once, then answers each question with Apple's on-device model, keeping one
/// conversation so follow-up questions build on the earlier ones.
final class Brain: @unchecked Sendable {
    static let instructions = """
        You answer questions about what is on the user's phone screen. The text recognized on the screen \
        is given in the first message. Answer in at most three short sentences, plainly. If the screen \
        text does not contain the answer, say so.
        """
    /// How much of the screen text goes to the model. The on-device model's
    /// context is about 4,000 tokens, shared by the screen text and the
    /// conversation.
    static let screenBudget = 6000

    /// What the text recognition found, or why it found nothing.
    enum Screen {
        case text([String], seconds: Double)
        case noPicture
        case failed(String)
    }

    private let screen: Task<Screen, Never>
    private var session: LanguageModelSession?
    private var sentScreen = false
    private let log: (String) -> Void

    /// Starts reading the text in the picture at `imageURL` straight away, off
    /// the main thread.
    init(imageURL: URL?, log: @escaping (String) -> Void = { _ in }) {
        self.log = log
        let data = imageURL.flatMap(Self.read)
        screen = Task.detached(priority: .userInitiated) {
            guard let data else { return .noPicture }
            return Self.recognize(data)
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
        let screen = await screen.value
        let lines: [String]
        switch screen {
        case .text(let found, _): lines = found
        case .noPicture: lines = []
        case .failed(let reason): return "I couldn't read the screen: \(reason)"
        }
        let screenText = Self.trimmed(lines)

        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return Self.withoutModel(screenText, reason: model.availability)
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

    // MARK: Text recognition

    private static func read(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    private static func recognize(_ data: Data) -> Screen {
        let start = Date()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: data, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return .failed(error.localizedDescription)
        }
        let observations = request.results ?? []
        let lines = inReadingOrder(observations).compactMap { $0.topCandidates(1).first?.string }
        return .text(lines, seconds: Date().timeIntervalSince(start))
    }

    /// Sorts text boxes top to bottom, and left to right within a row. Boxes
    /// whose vertical centres are close count as one row.
    private static func inReadingOrder(_ boxes: [VNRecognizedTextObservation]) -> [VNRecognizedTextObservation] {
        let sorted = boxes.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[VNRecognizedTextObservation]] = []
        for box in sorted {
            if let last = rows.last?.last,
                abs(last.boundingBox.midY - box.boundingBox.midY) < min(last.boundingBox.height, box.boundingBox.height) / 2
            {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.flatMap { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
    }

    // MARK: Words

    private static func trimmed(_ lines: [String]) -> String {
        var text = ""
        for line in lines {
            if text.count + line.count + 1 > screenBudget { break }
            text += line + "\n"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func withoutModel(_ screenText: String, reason: SystemLanguageModel.Availability) -> String {
        let why: String
        switch reason {
        case .unavailable(.deviceNotEligible): why = "this device can't run Apple's model"
        case .unavailable(.appleIntelligenceNotEnabled): why = "Apple Intelligence is turned off"
        case .unavailable(.modelNotReady): why = "Apple's model is still downloading"
        default: why = "Apple's model isn't available"
        }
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
