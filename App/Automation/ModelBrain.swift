import CoreGraphics
import Foundation
import FoundationModels

/// Has Apple's on-device model write a short plan in ScriptedBrain's steps, then carries it out
/// with ScriptedBrain. When a step can't be done, the model plans again from the screen it is on.
/// Plans stop before a tap that sends, posts, pays or deletes, so Alara makes that one.
final class PlanBrain: AgentBrain, @unchecked Sendable {
    static let instructions = """
        You plan how to carry out the user's request on their iPhone. Write the steps a person would take, \
        each in one of these forms: open <app name>, tap <words shown on it>, type <text>, scroll down, \
        scroll up, go back, go home, wait 1.
        Write only the steps the request needs, in its order, and nothing after it is carried out. \
        For open, give the app's name as it appears under its icon; open goes to the home screen by itself. \
        For tap, use the words exactly as they appear on the screen. Leave out the last tap that sends, \
        posts, pays or deletes: the user makes it.
        """

    /// Names that aren't an app, which the model sometimes writes after open.
    static let notApps: Set<String> = ["app", "apps", "the app", "home", "home screen", "the home screen", "app library", "the app library"]

    @Generable
    struct Plan {
        @Guide(description: "The steps in order, at most eight.")
        var steps: [String]
    }

    static let finalWords = ["send", "post", "pay", "buy", "purchase", "order", "delete", "remove", "submit", "publish", "share"]

    let answer: String
    let log: (String) -> Void
    private var scripted: ScriptedBrain?
    private var planStart = 0
    private var plans = 0
    private var stoppedBefore: String?

    /// Steps already written, by Claude in the card, followed before the model plans anything.
    private var given: [String]?

    init(answer: String = "", steps: [String]? = nil, log: @escaping (String) -> Void = { _ in }) {
        self.answer = answer
        self.given = steps
        self.log = log
    }

    func next(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction {
        if scripted == nil {
            if let failure = await plan(goal: goal, screen: screen, history: history) { return failure }
        }
        guard let scripted else { return .fail("no plan") }
        let action = await scripted.next(goal: goal, screen: screen, history: Array(history[planStart...]))
        switch action {
        case .done:
            if let stoppedBefore { return .done("Ready for you to tap \(stoppedBefore).") }
            return .done("Done.")
        case .fail(let reason) where plans < 3:
            log("plan step failed: \(reason); planning again")
            self.scripted = nil
            if let failure = await plan(goal: goal, screen: screen, history: history) { return failure }
            return await next(goal: goal, screen: screen, history: history)
        default:
            return action
        }
    }

    func needsElements(of bundleID: String, goal: String, history: [AgentStep]) -> Bool {
        if let scripted { return scripted.needsElements(of: bundleID, goal: goal, history: Array(history[planStart...])) }
        guard let given else { return true }
        return ScriptedBrain(steps: given).needsElements(of: bundleID, goal: goal, history: [])
    }

    /// Asks the model for a plan from the request and the screen. Returns an action only when
    /// there is no plan to follow.
    private func plan(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction? {
        if let given {
            self.given = nil
            plans += 1
            return use(given, from: "Claude's steps", history: history)
        }
        guard case .available = SystemLanguageModel.default.availability else {
            return .fail("Apple's on-device model isn't available")
        }
        plans += 1
        var prompt = "Request: \(goal)\n"
        if !answer.isEmpty { prompt += "What the answer said: \(answer)\n" }
        let done = history.filter { $0.action != .wait(0) }.suffix(10).map { "- \($0.action)" + ($0.error.map { " (failed: \($0))" } ?? "") }
        if !done.isEmpty { prompt += "Already done:\n" + done.joined(separator: "\n") + "\n" }
        let appName = screen.elements.first { $0.typeName == "application" }?.label ?? screen.bundleID
        prompt += "App in front: \(screen.bundleID == ScriptedBrain.springBoard ? "the home screen" : appName)\n"
        prompt += "On the screen:\n" + ModelBrain.describe(screen, numbered: false)
        let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: Self.instructions)
        let plan: Plan
        do {
            plan = try await session.respond(to: prompt, generating: Plan.self, options: GenerationOptions(temperature: 0)).content
        } catch {
            return .fail("the model gave no plan: \(error)")
        }
        return use(plan.steps, from: "plan \(plans)", history: history)
    }

    /// Follows `written`, dropping what isn't a step and stopping before a final tap that sends,
    /// posts, pays or deletes.
    private func use(_ written: [String], from source: String, history: [AgentStep]) -> AgentAction? {
        var steps: [String] = []
        stoppedBefore = nil
        for step in written.prefix(12) {
            let words = step.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if words.hasPrefix("open "), Self.notApps.contains(String(words.dropFirst(5))) { continue }
            if words.hasPrefix("tap "), ["apps", "app library", "home screen"].contains(String(words.dropFirst(4))) { continue }
            if words.hasPrefix("tap "), Self.finalWords.contains(where: { words.contains($0) }) {
                stoppedBefore = String(step.dropFirst(4))
                break
            }
            steps.append(step)
        }
        log("\(source): " + steps.joined(separator: " | ") + (stoppedBefore.map { " | (leaves \"\($0)\" to you)" } ?? ""))
        if steps.isEmpty {
            return stoppedBefore.map { .done("Ready for you to tap \($0).") } ?? .fail("the model's plan was empty")
        }
        scripted = ScriptedBrain(steps: steps)
        planStart = history.count
        return nil
    }
}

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
        @Guide(description: "What to do next: tap an element, type into the focused field, scrollDown or scrollUp, back to the previous screen, home to go to the home screen where app icons are, or done.")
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

    static func describe(_ screen: Screen, numbered: Bool = true) -> String {
        listed(screen).enumerated().map { index, element in
            var line = numbered ? "\(index) \(element.typeName)" : element.typeName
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
            if let back = ScriptedBrain.backButton(on: screen) { return .tap(back.center, what: "back, \"\(back.text)\"") }
            return .swipe(from: CGPoint(x: 8, y: middle.y), to: CGPoint(x: size.width * 0.7, y: middle.y), what: "back from the left edge")
        case .home:
            return .home
        case .done:
            return .done(step.text ?? "Done")
        }
    }
}
