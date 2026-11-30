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
    /// How long each screen read took before this step was decided.
    var reads: [Double] = []
    var actSeconds: Double = 0
}

/// Decides the next action from the goal, the current screen and what has happened so far.
/// The scripted brain fills this slot now; a model fills it later.
protocol AgentBrain {
    func next(goal: String, screen: Screen, history: [AgentStep]) async -> AgentAction
    /// Whether the next decision needs the elements of the app in front, or only which app it is.
    func needsElements(of bundleID: String, goal: String, history: [AgentStep]) -> Bool
}

extension AgentBrain {
    func needsElements(of bundleID: String, goal: String, history: [AgentStep]) -> Bool { true }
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
        var reads: [Double] = []
        for _ in 0..<maxSteps {
            var screen: Screen
            let readStart = Date()
            let previous = history.last { $0.action != .wait(0) }
            if let unchanged {
                screen = unchanged
            } else {
                do {
                    let current = history
                    screen = try await freshScreen(after: previous, reads: &reads) { brain.needsElements(of: $0, goal: goal, history: current) }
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
            var action = await decide(goal: goal, brain: brain, screen: screen, history: history)
            // A decision made on a screen that may still be moving or filling in is checked
            // before it is acted on. A tap goes ahead once the element under the point is where
            // the read had it; anything else once a second read shows the same layout. Otherwise
            // the screen is read and decided again. A screen read more than a second ago, such as
            // one kept while a plan was written, counts as moving too.
            if let previous, Self.moves(previous.action) || Date().timeIntervalSince(screen.read) > 1 {
                for _ in 0..<4 {
                    if action.isFinal { break }
                    if case .wait = action { break }
                    if let point = Self.point(of: action), Date().timeIntervalSince(screen.read) <= 1, await isSteady(screen, at: point) { break }
                    try? await Task.sleep(for: .seconds(0.2))
                    let started = Date()
                    guard let again = try? await control.readScreen(only: onlyApps) else { break }
                    reads.append(Date().timeIntervalSince(started))
                    if Self.layout(again) == Self.layout(screen) { break }
                    screen = again
                    if let onlyApps, !onlyApps.contains(screen.bundleID) { action = .wait(0); break }
                    action = await decide(goal: goal, brain: brain, screen: screen, history: history)
                }
            }
            // A wait of zero changes nothing on screen, so the next decision reuses this read.
            unchanged = action == .wait(0) ? screen : nil
            var step = AgentStep(screen: screen, action: action)
            step.readSeconds = Date().timeIntervalSince(readStart)
            step.reads = reads
            reads = []
            let actStart = Date()
            if !action.isFinal {
                do {
                    if let covered = await coveredPoint(of: action, on: screen) {
                        step.error = "\(covered) was over the point, so the tap was left out"
                    } else {
                        try await perform(action)
                    }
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

    private func decide(goal: String, brain: AgentBrain, screen: Screen, history: [AgentStep]) async -> AgentAction {
        let action = await brain.next(goal: goal, screen: screen, history: history)
        // The same action twice already, on the same screen, means it isn't getting anywhere.
        let acted = history.filter { $0.action != .wait(0) }.suffix(2)
        if !action.isFinal, action != .wait(0), acted.count == 2,
            acted.allSatisfy({ $0.action == action && Self.looks($0.screen) == Self.looks(screen) }) {
            return .fail("the same step did nothing three times: \(action)")
        }
        return action
    }

    /// Actions after which the screen keeps moving for a moment.
    static func moves(_ action: AgentAction) -> Bool {
        switch action {
        case .tap, .longPress, .open, .home, .swipe: return true
        default: return false
        }
    }

    static func point(of action: AgentAction) -> CGPoint? {
        switch action {
        case .tap(let point, _), .longPress(let point, _): return point
        default: return nil
        }
    }

    /// Whether the element under the point, read on its own, is at the place the screen read had
    /// an element of its kind.
    private func isSteady(_ screen: Screen, at point: CGPoint) async -> Bool {
        guard let now = try? await control.element(at: point) else { return false }
        return screen.elements.contains { element in
            element.type == now.type && element.text == now.text
                && abs(element.frame.minX - now.frame.minX) < 2 && abs(element.frame.minY - now.frame.minY) < 2
                && abs(element.frame.width - now.frame.width) < 2 && abs(element.frame.height - now.frame.height) < 2
        }
    }

    /// Reads the screen. After a tap or anything else that changes screens, a read that still
    /// shows the screen from before is taken again, twice at most, since the new one can take a
    /// moment to come up.
    private func freshScreen(after previous: AgentStep?, reads: inout [Double], wants: @escaping @Sendable (String) -> Bool) async throws -> Screen {
        var started = Date()
        var screen = try await control.readScreen(only: onlyApps, wants: wants)
        reads.append(Date().timeIntervalSince(started))
        // Turning Automation Mode on can bring up Face ID, and its sheet stays up for a moment
        // after it passes. The agent waits for it, up to a minute, and never acts on it.
        for _ in 0..<120 where PhoneControl.systemSheets.contains(screen.bundleID) {
            try? await Task.sleep(for: .seconds(0.5))
            started = Date()
            screen = try await control.readScreen(only: onlyApps, wants: wants)
            reads.append(Date().timeIntervalSince(started))
        }
        guard let previous else { return screen }
        // An app being opened is waited for until it is in front, up to 3 s.
        if case .open(let bundleID) = previous.action {
            for _ in 0..<15 where screen.bundleID != bundleID {
                try? await Task.sleep(for: .seconds(0.2))
                started = Date()
                screen = try await control.readScreen(only: onlyApps, wants: wants)
                reads.append(Date().timeIntervalSince(started))
            }
        }
        switch previous.action {
        case .tap, .longPress, .open, .home: break
        default: return screen
        }
        for _ in 0..<4 where Self.looks(screen) == Self.looks(previous.screen) {
            try? await Task.sleep(for: .seconds(0.2))
            started = Date()
            screen = try await control.readScreen(only: onlyApps, wants: wants)
            reads.append(Date().timeIntervalSince(started))
        }
        return screen
    }

    /// What a screen shows and where, rounded to a few points.
    static func layout(_ screen: Screen) -> String {
        screen.bundleID + "|" + screen.visible.map { element in
            let f = element.frame
            return "\(element.typeName) \(element.text) \(Int(f.minX / 4)),\(Int(f.minY / 4)),\(Int(f.width / 4)),\(Int(f.height / 4))"
        }.joined(separator: "|")
    }

    /// What a screen shows, to tell whether an action changed it.
    static func looks(_ screen: Screen) -> String {
        screen.bundleID + "|" + screen.visible.map { "\($0.typeName) \($0.text)" }.joined(separator: "|")
    }

    /// For a tap or long press, waits up to 5 s for whatever else is over the point, such as a
    /// notification banner, to go away. Returns what is still there, or nil when the point
    /// belongs to the app the action was meant for.
    private func coveredPoint(of action: AgentAction, on screen: Screen) async -> String? {
        let point: CGPoint
        switch action {
        case .tap(let at, _), .longPress(let at, _): point = at
        default: return nil
        }
        var over = ""
        for _ in 0..<10 {
            guard let front = try? await control.app(at: point) else { return nil }
            if front.bundleID == screen.bundleID { return nil }
            over = front.bundleID
            try? await Task.sleep(for: .seconds(0.5))
        }
        return over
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
        case .home: return 0.6
        case .open: return 0.3
        case .tap, .longPress: return 0.3
        case .swipe: return 0.3
        case .type: return 0.5
        case .wait, .done, .fail: return 0
        }
    }
}

/// Follows goals written as steps joined by "then": "open Claude Phone then scroll down then tap
/// Try the card". It knows open, tap, long press, type, scroll, swipe, go home, go back and wait.
struct ScriptedBrain: AgentBrain {
    static let springBoard = "com.apple.springboard"
    /// How a tap on a switch is described, which the check after it goes by.
    static let switchTap = "the switch for"
    /// Search pulled down from the home screen runs as its own app.
    static let search = "com.apple.Spotlight"
    /// Apple's apps by the name under their icons.
    static let appleApps: [String: String] = [
        "settings": "com.apple.Preferences", "safari": "com.apple.mobilesafari", "notes": "com.apple.mobilenotes",
        "calendar": "com.apple.mobilecal", "photos": "com.apple.mobileslideshow", "camera": "com.apple.camera",
        "messages": "com.apple.MobileSMS", "mail": "com.apple.mobilemail", "maps": "com.apple.Maps",
        "clock": "com.apple.mobiletimer", "reminders": "com.apple.reminders", "app store": "com.apple.AppStore",
        "music": "com.apple.Music", "phone": "com.apple.mobilephone", "contacts": "com.apple.MobileAddressBook",
        "files": "com.apple.DocumentsApp", "weather": "com.apple.weather", "shortcuts": "com.apple.shortcuts",
        "health": "com.apple.Health", "wallet": "com.apple.Passbook", "calculator": "com.apple.calculator",
        "facetime": "com.apple.facetime", "podcasts": "com.apple.podcasts", "books": "com.apple.iBooks",
        "find my": "com.apple.findmy", "translate": "com.apple.Translate", "voice memos": "com.apple.VoiceMemos",
        "tv": "com.apple.tv", "freeform": "com.apple.freeform", "journal": "com.apple.journal",
        "passwords": "com.apple.Passwords", "stocks": "com.apple.stocks", "measure": "com.apple.measure",
    ]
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
        if ["go back", "back", "go back to the previous screen"].contains(words) {
            if !tries.isEmpty { return finished }
            if let back = Self.backButton(on: screen) { return .tap(back.center, what: "back, \"\(back.text)\"") }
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
            if tries.contains(where: { if case .type = $0.action { return true } else { return false } }) { return finished }
            // Typing goes to whatever has focus, so it needs a text field that has it. A field
            // just tapped takes a moment to get focus, so it is waited for, up to 1.5 s.
            let fields: Set<String> = ["textfield", "securefield", "searchfield", "textview"]
            // Apps don't always mark the field, and keys showing mean one has focus.
            let ready = screen.visible.contains { $0.focused && fields.contains($0.typeName) }
                || (screen.keyboardUp && screen.visible.contains { fields.contains($0.typeName) })
            // Text left in the field from before is cleared first, so the typing replaces it.
            if ready, !tries.contains(where: { if case .tap(_, let what) = $0.action { return what.hasPrefix("clear") } else { return false } }),
                screen.visible.contains(where: { fields.contains($0.typeName) && !($0.value ?? "").trimmingCharacters(in: .whitespaces).isEmpty && $0.value != $0.placeholder }),
                let clear = screen.visible.first(where: { $0.isActionable && ["clear text", "clear"].contains($0.text.lowercased()) }) {
                return .tap(clear.center, what: "clear the field before typing")
            }
            guard ready else {
                if tries.count < 3 { return .wait(0.5) }
                return .fail("no text field is ready to type \"\(unquote(text))\" into")
            }
            return .type(unquote(text))
        }
        if let name = rest(after: ["long press", "hold"]) {
            if !tries.isEmpty { return finished }
            guard let target = screen.find(unquote(name)).first else { return .fail("can't see \"\(unquote(name))\" on screen") }
            return .longPress(target.center, what: "\"\(target.text)\"")
        }
        if let name = rest(after: ["tap", "press", "click", "select", "choose"]) {
            // Taps on a back button are part of looking; any other tap finishes the step.
            func backTap(_ step: AgentStep) -> Bool { if case .tap(_, let what) = step.action { return what.hasPrefix("back") || what.hasPrefix("clear") } else { return false } }
            let wanted = unquote(name)
            // A tap that changed the screen finishes the step. One that left it as it was missed:
            // that spot is ruled out and the looking goes on, up to two misses.
            var missed: [CGPoint] = []
            for (index, step) in tries.enumerated() {
                guard case .tap(let point, let what) = step.action, !backTap(step) else { continue }
                let after = index + 1 < tries.count ? tries[index + 1].screen : screen
                // A switch tap counts only when the switch changed, since the page around it
                // can change for other reasons.
                if what.hasPrefix(Self.switchTap) {
                    let value = { (screen: Screen) in screen.visible.first { $0.typeName == "switch" && $0.frame.contains(point) }?.value }
                    if value(step.screen) != value(after) { return finished }
                } else if Agent.looks(step.screen) != Agent.looks(after) {
                    return finished
                }
                missed.append(point)
            }
            if missed.count >= 2 { return .fail("tapping \"\(wanted)\" changed nothing on the screen") }
            func ruledOut(_ element: ScreenElement) -> Bool {
                missed.contains { abs($0.x - element.center.x) < 12 && abs($0.y - element.center.y) < 12 }
            }
            // A name of one or two characters, or a number, has to match whole.
            let short = wanted.count <= 2 || Double(wanted) != nil
            let lower = wanted.lowercased()
            let found = screen.find(wanted).filter { !ruledOut($0) }
            var exact = found.filter { $0.text.lowercased() == lower || $0.label?.lowercased() == lower }
            // When the next step types, the tap is for a text field: "tap Search" in Settings is
            // the search field, not the row that opens Search settings.
            let fields: Set<String> = ["searchfield", "textfield", "securefield", "textview"]
            if index + 1 < steps.count, steps[index + 1].lowercased().hasPrefix("type ") {
                let field = exact.first { fields.contains($0.typeName) } ?? found.first { fields.contains($0.typeName) }
                    ?? (lower.hasPrefix("search") ? screen.visible.first { $0.typeName == "searchfield" && !ruledOut($0) } : nil)
                if let field { exact = [field] }
            }
            // Words that only appear inside a longer label are a fallback, used once scrolling
            // hasn't turned up the words on their own.
            var partial = short ? [] : found.filter { $0.isActionable }
            // Failing that, the button sharing most of the words: apps rename things between
            // versions ("Battery Health & Charging", "Battery Health"). Two thirds of the words
            // is close enough to tap at once; half waits until the page has been looked through.
            if partial.isEmpty, !short {
                let words = Self.words(lower)
                let scored = screen.visible.filter { $0.isActionable && !ruledOut($0) }.map { ($0, Self.words($0.text.lowercased()).intersection(words).count) }
                if words.count > 1, let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 {
                    if best.1 * 3 >= words.count * 2 { return .tap(best.0.center, what: "\"\(best.0.text)\"") }
                    if best.1 * 2 >= words.count { partial = [best.0] }
                }
            }
            // Rows under a toolbar floating at the bottom, or near the bottom edge, are moved
            // up into the open first, twice at most.
            let nudges = tries.filter { if case .swipe(_, _, let what) = $0.action { return what.hasPrefix("nudge") } else { return false } }.count
            let bars = screen.visible.filter { ["toolbar", "tabbar"].contains($0.typeName) && $0.frame.minY > size.height / 2 }
            let floor = min(bars.map(\.frame.minY).min() ?? size.height, size.height - 100)
            // Text fields near the bottom float over the page themselves.
            func hidden(_ element: ScreenElement) -> Bool {
                !fields.contains(element.typeName) && element.center.y > floor && !bars.contains { $0.frame.contains(element.center) && $0.frame.height < 120 && element.frame.height < $0.frame.height }
            }
            // A row with a switch flips only from the switch itself at the row's right end; its
            // words alone don't take the tap.
            func toggle(for target: ScreenElement) -> CGPoint? {
                let switches = screen.visible.filter { $0.typeName == "switch" && abs($0.center.y - target.center.y) < 12 }
                let points = switches.filter { $0.frame.width < 120 }.map(\.center)
                    + switches.filter { $0.frame.width >= 120 }.map { CGPoint(x: $0.frame.maxX - 40, y: $0.center.y) }
                return points.first { point in !missed.contains { abs($0.x - point.x) < 12 && abs($0.y - point.y) < 12 } }
            }
            if let target = exact.first(where: { $0.isActionable }) {
                if hidden(target), nudges < 2 {
                    return .swipe(from: CGPoint(x: middle.x, y: size.height * 0.6), to: CGPoint(x: middle.x, y: size.height * 0.35), what: "nudge up to bring \"\(target.text)\" into the open")
                }
                if let point = toggle(for: target) {
                    // A switch already the way the request asks for is left as it is.
                    let ask = goal.lowercased()
                    let state = screen.visible.first { $0.typeName == "switch" && $0.frame.contains(point) }?.value
                    if state == "0", ["turn off", "switch off", "disable", "stop "].contains(where: ask.contains) { return finished }
                    if state == "1", ["turn on", "switch on", "enable"].contains(where: ask.contains) { return finished }
                    return .tap(point, what: "\(Self.switchTap) \"\(wanted)\"")
                }
                return .tap(target.center, what: "\"\(target.text)\"")
            }
            // The words as the title in the middle of the top bar: this is already their page.
            if tries.isEmpty, exact.contains(where: { !$0.isActionable && $0.center.y < 140 && abs($0.center.x - middle.x) < 40 }) { return finished }
            if let target = exact.first { return .tap(target.center, what: "\"\(target.text)\"") }
            // Scrolling the home screen opens search, so there it gives up instead.
            if screen.bundleID == Self.springBoard {
                if let target = partial.first { return .tap(target.center, what: "\"\(target.text)\"") }
                return .fail("can't see \"\(wanted)\" on the home screen")
            }
            let backs = tries.filter(backTap).count
            let sinceBack = tries.reversed().prefix { !backTap($0) }
            func scrolled(_ way: String) -> [AgentStep] {
                sinceBack.filter { if case .swipe(_, _, let what) = $0.action { return what.hasPrefix(way) } else { return false } }
            }
            let downs = scrolled("down"), ups = scrolled("up")
            // A scroll that left the screen as it was means the page ends that way.
            let lastScroll = sinceBack.first { if case .swipe = $0.action { return true } else { return false } }
            let pageEnds = lastScroll.map { Agent.looks($0.screen) == Agent.looks(screen) } ?? false
            // A search that is open with the keyboard up shows only recent searches; close it.
            if screen.keyboardUp, screen.visible.contains(where: { $0.typeName == "searchfield" }),
                !tries.contains(where: { if case .tap(_, let what) = $0.action { return what.hasPrefix("clear") } else { return false } }),
                let close = screen.visible.first(where: { $0.isActionable && ["close", "cancel", "done"].contains($0.text.lowercased()) }) {
                return .tap(close.center, what: "clear away the open search to look for \"\(wanted)\"")
            }
            let top = CGPoint(x: middle.x, y: size.height * 0.3), bottom = CGPoint(x: middle.x, y: size.height * 0.7)
            // Down the page first, then, from its end, back up past where it started.
            if ups.isEmpty, !(pageEnds && !downs.isEmpty), downs.count < 4 {
                return .swipe(from: bottom, to: top, what: "down to look for \"\(wanted)\"")
            }
            if !(pageEnds && !ups.isEmpty), ups.count < downs.count + 4 {
                return .swipe(from: top, to: bottom, what: "up to look for \"\(wanted)\"")
            }
            if let target = partial.first { return .tap(target.center, what: "\"\(target.text)\"") }
            // Not on this page: go back a screen and look there, the way a person does.
            if backs < 4, let back = Self.backButton(on: screen) {
                return .tap(back.center, what: "back, \"\(back.text)\", to look for \"\(wanted)\"")
            }
            return .fail("can't find \"\(wanted)\" on this screen")
        }
        if let name = rest(after: ["open", "launch", "go to"]) {
            return open(unquote(name), screen: screen, tries: tries)
        }
        return .fail("don't know how to \"\(step)\"")
    }

    /// The first try at opening an app by its bundle ID needs only to know which app is in front.
    func needsElements(of bundleID: String, goal: String, history: [AgentStep]) -> Bool {
        let steps = self.steps ?? Self.steps(of: goal)
        let (index, tries) = current(history)
        guard index < steps.count, tries.isEmpty else { return true }
        let step = steps[index]
        guard let prefix = ["open ", "launch ", "go to "].first(where: { step.lowercased().hasPrefix($0) }) else { return true }
        let name = String(step.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        guard let target = name.contains(".") && !name.contains(" ") ? name : Self.appleApps[name.lowercased()] else { return true }
        return target == bundleID
    }

    /// An app opens on the page it last showed. Steps written as "open Settings, tap General"
    /// start from its first page, so this goes back until there is no back button, or a back
    /// tap changes nothing, six screens at most.
    private func toFirstPage(_ screen: Screen, tries: [AgentStep]) -> AgentAction {
        let backs = tries.filter { if case .tap(_, let what) = $0.action { return what.hasPrefix("back to the first page") } else { return false } }
        if let last = backs.last, Agent.looks(last.screen) == Agent.looks(screen) { return .wait(0) }
        if backs.count < 6, let back = Self.backButton(on: screen) {
            return .tap(back.center, what: "back to the first page, \"\(back.text)\"")
        }
        return .wait(0)
    }

    /// The words of a label, without small joining words.
    static func words(_ text: String) -> Set<String> {
        Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["and", "the", "a", "of", "to", "my"].contains($0) })
    }

    /// The button that goes back a screen: one labelled Back, or else the button at the top left,
    /// which is labelled with the previous screen's title.
    static func backButton(on screen: Screen) -> ScreenElement? {
        let buttons = screen.visible.filter { $0.typeName == "button" && $0.isActionable }
        if let back = buttons.first(where: { $0.text.lowercased() == "back" }) { return back }
        // Icon names such as "chevron" belong to rows and their disclosure arrows, not to the
        // back button, and slivers a few points wide are rows scrolled out of the way.
        let icons: Set<String> = ["chevron", "more", "ellipsis", "close", "add", "search", "edit", "cancel", "done", "select", ""]
        return buttons.filter {
            $0.center.y < 140 && $0.center.x < screen.size.width / 3 && $0.frame.width >= 20 && !icons.contains($0.text.lowercased())
        }.min { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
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
        // A bundle ID, or the name of one of Apple's apps, opens straight away.
        if let bundleID = name.contains(".") && !name.contains(" ") ? name : Self.appleApps[wanted] {
            if screen.bundleID == bundleID { return toFirstPage(screen, tries: tries) }
            return tries.isEmpty ? .open(bundleID: bundleID) : .fail("\(name) didn't open")
        }
        if screen.bundleID != Self.springBoard, screen.bundleID != Self.search {
            if tapped || appLabel == wanted { return toFirstPage(screen, tries: tries) }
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
