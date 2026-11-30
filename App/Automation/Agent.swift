import CoreGraphics
import Foundation

/// One thing the agent does to the phone.
enum AgentAction: Equatable, CustomStringConvertible {
    case tap(CGPoint, what: String)
    case longPress(CGPoint, what: String)
    case type(String)
    case swipe(from: CGPoint, to: CGPoint, what: String)
    case home
    case open(bundleID: String)
    case wait(Double)
    case done(String)
    case fail(String)

    var description: String {
        switch self {
        case .tap(let point, let what): return "tap \(what) at \(Int(point.x)),\(Int(point.y))"
        case .longPress(let point, let what): return "long press \(what) at \(Int(point.x)),\(Int(point.y))"
        case .type(let text): return "type \"\(text)\""
        case .swipe(_, _, let what): return "swipe \(what)"
        case .home: return "go home"
        case .open(let bundleID): return "open \(bundleID)"
        case .wait(let seconds): return "wait \(seconds) s"
        case .done(let message): return "done: \(message)"
        case .fail(let reason): return "stopped: \(reason)"
        }
    }

    var isFinal: Bool {
        switch self {
        case .done, .fail: return true
        default: return false
        }
    }
}

struct AgentStep {
    var screen: Screen
    var action: AgentAction
    var error: String?
    var readSeconds: Double = 0
    var actSeconds: Double = 0
}

/// Decides the next action from the goal, the current screen and what has happened so far.
/// The scripted brain fills this slot now; a model fills it later.
protocol AgentBrain {
    func next(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction
}

/// Reads the screen, asks the brain, acts, and repeats until the brain says it is done.
struct Agent {
    var control = PhoneControl.shared
    var maxSteps = 40
    /// When set, the agent works only in these apps. If another app comes to the front, it goes
    /// home without reading that app and stops.
    var onlyApps: Set<String>? = nil

    func run(goal: String, brain: AgentBrain, onStep: (AgentStep) async -> Void = { _ in }) async -> [AgentStep] {
        var history: [AgentStep] = []
        var unchanged: Screen?
        for _ in 0..<maxSteps {
            let screen: Screen
            let readStart = Date()
            if let unchanged {
                screen = unchanged
            } else {
                do {
                    screen = try await control.readScreen(only: onlyApps)
                } catch {
                    let step = AgentStep(screen: Screen(bundleID: "", elements: [], size: .zero), action: .fail("could not read the screen: \(error)"))
                    history.append(step)
                    await onStep(step)
                    return history
                }
            }
            if let onlyApps, !onlyApps.contains(screen.bundleID) {
                try? await perform(.home)
                let step = AgentStep(screen: screen, action: .fail("\(screen.bundleID) came to the front, which this run stays out of; went home"))
                history.append(step)
                await onStep(step)
                return history
            }
            var action = await brain.next(goal: goal, screen: screen, history: history)
            // The same action twice already, on the same screen, means it isn't getting anywhere.
            let acted = history.filter { $0.action != .wait(0) }.suffix(2)
            if !action.isFinal, action != .wait(0), acted.count == 2,
                acted.allSatisfy({ $0.action == action && Self.looks($0.screen) == Self.looks(screen) }) {
                action = .fail("the same step did nothing three times: \(action)")
            }
            // A wait of zero changes nothing on screen, so the next decision reuses this read.
            unchanged = action == .wait(0) ? screen : nil
            var step = AgentStep(screen: screen, action: action)
            step.readSeconds = Date().timeIntervalSince(readStart)
            let actStart = Date()
            if !action.isFinal {
                do {
                    try await perform(action)
                } catch {
                    step.error = "\(error)"
                }
            }
            step.actSeconds = Date().timeIntervalSince(actStart)
            history.append(step)
            await onStep(step)
            if action.isFinal { return history }
            try? await Task.sleep(for: .seconds(settle(after: action)))
        }
        let last = history.last?.screen ?? Screen(bundleID: "", elements: [], size: .zero)
        let step = AgentStep(screen: last, action: .fail("gave up after \(maxSteps) steps"))
        history.append(step)
        await onStep(step)
        return history
    }

    /// What a screen shows, to tell whether an action changed it.
    static func looks(_ screen: Screen) -> String {
        screen.bundleID + "|" + screen.visible.map { "\($0.typeName) \($0.text)" }.joined(separator: "|")
    }

    func perform(_ action: AgentAction) async throws {
        switch action {
        case .tap(let point, _): try await control.tap(point)
        case .longPress(let point, _): try await control.longPress(point)
        case .type(let text): try await control.type(text)
        case .swipe(let from, let to, _): try await control.swipe(from: from, to: to, duration: 0.3)
        case .home: try await control.press(1)
        case .open(let bundleID): try await control.open(bundleID)
        case .wait(let seconds): try? await Task.sleep(for: .seconds(seconds))
        case .done, .fail: break
        }
    }

    private func settle(after action: AgentAction) -> Double {
        switch action {
        case .home, .open: return 1.5
        case .tap, .longPress: return 1.0
        case .swipe: return 0.8
        case .type: return 0.5
        case .wait, .done, .fail: return 0
        }
    }
}

/// Follows goals written as steps joined by "then": "open Claude Phone then scroll down then tap
/// Try the card". It knows open, tap, long press, type, scroll, swipe, go home, go back and wait.
struct ScriptedBrain: AgentBrain {
    static let springBoard = "com.apple.springboard"
    /// Search pulled down from the home screen runs as its own app.
    static let search = "com.apple.Spotlight"
    /// Steps given one by one, used in place of splitting the goal.
    var steps: [String]? = nil

    static func steps(of goal: String) -> [String] {
        goal.replacingOccurrences(of: ",", with: " then ")
            .components(separatedBy: " then ")
            .flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty }
    }

    /// Which step of the goal the history has reached. Each step ends with a `done` marker
    /// action carried as a wait of zero seconds.
    private func current(_ history: [AgentStep]) -> (index: Int, tries: [AgentStep]) {
        var index = 0
        var tries: [AgentStep] = []
        for step in history {
            if case .wait(0) = step.action { index += 1; tries = [] } else { tries.append(step) }
        }
        return (index, tries)
    }

    func next(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction {
        let steps = self.steps ?? Self.steps(of: goal)
        let (index, tries) = current(history)
        guard index < steps.count else { return .done("all \(steps.count) steps finished") }
        let step = steps[index]
        let words = step.lowercased()
        let size = screen.size
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)

        func rest(after prefixes: [String]) -> String? {
            for prefix in prefixes where words.hasPrefix(prefix + " ") {
                return String(step.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
        func unquote(_ text: String) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))
        }
        // A step that already acted once is finished, except open, which checks for the app.
        let finished = AgentAction.wait(0)

        if ["go home", "home", "go to the home screen", "go to home screen", "open the home screen", "open home screen"].contains(words) {
            return tries.isEmpty ? .home : finished
        }
        if words == "go back" || words == "back" {
            if !tries.isEmpty { return finished }
            if let back = screen.find("Back").first(where: { $0.isActionable }) { return .tap(back.center, what: "Back") }
            return .swipe(from: CGPoint(x: 8, y: size.height / 2), to: CGPoint(x: size.width * 0.7, y: size.height / 2), what: "back from the left edge")
        }
        if words.hasPrefix("wait") {
            if !tries.isEmpty { return finished }
            let seconds = Double(words.split(separator: " ").compactMap { Double($0) }.first ?? 1)
            return .wait(min(seconds, 10))
        }
        if let direction = rest(after: ["scroll", "swipe"]) {
            if !tries.isEmpty { return finished }
            let top = CGPoint(x: middle.x, y: size.height * 0.3), bottom = CGPoint(x: middle.x, y: size.height * 0.7)
            let left = CGPoint(x: size.width * 0.15, y: middle.y), right = CGPoint(x: size.width * 0.85, y: middle.y)
            let said = direction.lowercased().split { !$0.isLetter }.map(String.init)
            let way = said.first { ["down", "up", "left", "right", "top", "bottom"].contains($0) } ?? direction.lowercased()
            switch way {
            case "down", "bottom": return .swipe(from: bottom, to: top, what: "down")
            case "up", "top": return .swipe(from: top, to: bottom, what: "up")
            case "left": return .swipe(from: right, to: left, what: "left")
            case "right": return .swipe(from: left, to: right, what: "right")
            default: return .fail("don't know how to scroll \(direction)")
            }
        }
        if let text = rest(after: ["type", "write", "enter"]) {
            return tries.isEmpty ? .type(unquote(text)) : finished
        }
        if let name = rest(after: ["long press", "hold"]) {
            if !tries.isEmpty { return finished }
            guard let target = screen.find(unquote(name)).first else { return .fail("can't see \"\(unquote(name))\" on screen") }
            return .longPress(target.center, what: "\"\(target.text)\"")
        }
        if let name = rest(after: ["tap", "press", "click", "select", "choose"]) {
            if tries.contains(where: { if case .tap = $0.action { return true } else { return false } }) { return finished }
            let wanted = unquote(name)
            // A name of one or two characters, or a number, has to match whole.
            let short = wanted.count <= 2 || Double(wanted) != nil
            let found = screen.find(wanted).filter { !short || $0.text.lowercased() == wanted.lowercased() || $0.label?.lowercased() == wanted.lowercased() }
            if let target = found.first { return .tap(target.center, what: "\"\(target.text)\"") }
            // Scrolling the home screen opens search, so there it gives up instead.
            if screen.bundleID == Self.springBoard { return .fail("can't see \"\(wanted)\" on the home screen") }
            let scrolls = tries.filter { if case .swipe = $0.action { return true } else { return false } }.count
            if scrolls < 3 { return .swipe(from: CGPoint(x: middle.x, y: size.height * 0.7), to: CGPoint(x: middle.x, y: size.height * 0.3), what: "down to look for \"\(wanted)\"") }
            return .fail("can't find \"\(wanted)\" on screen")
        }
        if let name = rest(after: ["open", "launch", "go to"]) {
            return open(unquote(name), screen: screen, tries: tries)
        }
        return .fail("don't know how to \"\(step)\"")
    }

    /// Opens an app the way a person does: its icon when it is on the home screen page in view,
    /// otherwise by searching for it from the home screen. It never pages through the home screen.
    private func open(_ name: String, screen: Screen, tries: [AgentStep]) -> AgentAction {
        let size = screen.size
        let wanted = name.lowercased()
        let appLabel = screen.elements.first { $0.typeName == "application" }?.label?.lowercased()
        func did(_ test: (AgentAction) -> Bool) -> Bool { tries.contains { test($0.action) } }
        let tapped = did { if case .tap = $0 { return true } else { return false } }
        let typed = did { if case .type = $0 { return true } else { return false } }
        let swiped = did { if case .swipe = $0 { return true } else { return false } }
        // A bundle ID opens straight away.
        if name.contains("."), !name.contains(" ") {
            if screen.bundleID == name { return .wait(0) }
            return tries.isEmpty ? .open(bundleID: name) : .fail("\(name) didn't open")
        }
        if screen.bundleID != Self.springBoard, screen.bundleID != Self.search {
            if tapped || appLabel == wanted { return .wait(0) }
            return tries.count < 2 ? .home : .fail("couldn't get to the home screen")
        }
        func named(_ elements: [ScreenElement]) -> ScreenElement? {
            elements.first { $0.label?.lowercased() == wanted } ?? elements.first { $0.label?.lowercased().contains(wanted) == true }
        }
        let fields = screen.visible.filter { $0.typeName == "searchfield" || $0.typeName == "textfield" }
        if fields.isEmpty, !swiped, let icon = named(screen.visible.filter { $0.typeName == "icon" }) {
            return .tap(icon.center, what: "the \(icon.label ?? name) icon")
        }
        if typed {
            let afterTyping = tries.drop { if case .type = $0.action { return false } else { return true } }.dropFirst()
            let tappedResult = afterTyping.contains { if case .tap = $0.action { return true } else { return false } }
            let results = screen.visible.filter { $0.isActionable && $0.typeName != "searchfield" && $0.typeName != "textfield" && $0.typeName != "key" }
            if !tappedResult, let hit = named(results) { return .tap(hit.center, what: "\(hit.label ?? name) in search") }
            return tappedResult ? .fail("\(name) didn't open from search") : .fail("search shows no app called \(name)")
        }
        if let field = fields.first {
            if field.focused { return .type(name) }
            if !tapped { return .tap(field.center, what: "the search field") }
            return .type(name)
        }
        if !swiped {
            return .swipe(from: CGPoint(x: size.width / 2, y: size.height * 0.35), to: CGPoint(x: size.width / 2, y: size.height * 0.65), what: "down to search the home screen")
        }
        return .fail("couldn't open search on the home screen")
    }
}
