import CoreGraphics
import Foundation
import FoundationModels

/// Picks each next step with Apple's on-device model, from the request, the screen as a numbered
/// list and the steps so far. Each step is a fresh session, so the context stays small.
struct ModelBrain: AgentBrain {
    static let instructions = """
        You operate an iPhone for the user, one step at a time. You get the user's request, the screen \
        as a numbered list of elements, and the steps taken so far. Pick the one next step.
        Stop with done before anything that sends, posts, pays or deletes, so the user makes that tap.
        Say done when the request is carried out or can't be.
        """

    @Generable
    enum Kind: String {
        case tap, type, scrollDown, scrollUp, back, home, done
    }

    @Generable
    struct Step {
        @Guide(description: "What to do next.")
        var kind: Kind
        @Guide(description: "For tap, the number of the element in the list.")
        var element: Int?
        @Guide(description: "For type, the text to type. For done, one short sentence for the user.")
        var text: String?
    }

    var answer: String = ""
    var log: (String) -> Void = { _ in }

    /// The elements the model sees, numbered from 0, at most `limit` of them.
    static func listed(_ screen: Screen, limit: Int = 70) -> [ScreenElement] {
        Array(screen.visible.filter { $0.typeName != "application" }.prefix(limit))
    }

    static func describe(_ screen: Screen) -> String {
        listed(screen).enumerated().map { index, element in
            var line = "\(index) \(element.typeName)"
            let words = element.text.count > 80 ? String(element.text.prefix(80)) + "…" : element.text
            if !words.isEmpty { line += " \"\(words)\"" }
            if element.focused { line += " (focused)" }
            if element.selected { line += " (selected)" }
            if !element.enabled { line += " (disabled)" }
            return line
        }.joined(separator: "\n")
    }

    func next(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction {
        guard case .available = SystemLanguageModel.default.availability else {
            return .fail("Apple's on-device model isn't available")
        }
        let done = history.suffix(12).map { step in "- \(step.action)" + (step.error.map { " (failed: \($0))" } ?? "") }
        var prompt = "Request: \(goal)\n"
        if !answer.isEmpty { prompt += "What the answer said: \(answer)\n" }
        prompt += "App in front: \(screen.bundleID)\n"
        prompt += "Steps so far:\n" + (done.isEmpty ? "none" : done.joined(separator: "\n")) + "\n"
        prompt += "Screen:\n" + Self.describe(screen)
        let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: Self.instructions)
        let step: Step
        do {
            step = try await session.respond(to: prompt, generating: Step.self, options: GenerationOptions(temperature: 0)).content
        } catch {
            return .fail("the model gave no step: \(error)")
        }
        log("model step: \(step.kind.rawValue) element \(step.element.map(String.init) ?? "-") text \(step.text ?? "-")")
        let elements = Self.listed(screen)
        let size = screen.size
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        switch step.kind {
        case .tap:
            guard let index = step.element, elements.indices.contains(index) else { return .fail("the model picked an element that isn't on screen") }
            let element = elements[index]
            return .tap(element.center, what: element.text.isEmpty ? element.typeName : "\"\(element.text)\"")
        case .type:
            guard let text = step.text, !text.isEmpty else { return .fail("the model gave nothing to type") }
            return .type(text)
        case .scrollDown:
            return .swipe(from: CGPoint(x: middle.x, y: size.height * 0.7), to: CGPoint(x: middle.x, y: size.height * 0.3), what: "down")
        case .scrollUp:
            return .swipe(from: CGPoint(x: middle.x, y: size.height * 0.3), to: CGPoint(x: middle.x, y: size.height * 0.7), what: "up")
        case .back:
            if let back = screen.find("Back").first(where: { $0.isActionable }) { return .tap(back.center, what: "Back") }
            return .swipe(from: CGPoint(x: 8, y: middle.y), to: CGPoint(x: size.width * 0.7, y: middle.y), what: "back from the left edge")
        case .home:
            return .home
        case .done:
            return .done(step.text ?? "Done")
        }
    }
}
