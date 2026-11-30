import Foundation
import UIKit
import UserNotifications

/// Carries out the card's "Do it" requests: the app takes the request, keeps itself running, and
/// works the screen with the agent and the model brain. When the card had to open the app to
/// hand the request over, the app first switches back to the app Alara was in.
@MainActor
final class DoItRunner {
    static let shared = DoItRunner()

    private(set) var isRunning = false
    /// Limits the apps a request may work in, for tests.
    var onlyApps: Set<String>?
    /// Logs each screen the agent acts on, for tests.
    var showScreens = false
    private var sleepTimer: Task<Void, Never>?

    func start() {
        DoIt.observe(DoIt.waiting) { [weak self] in
            MainActor.assumeIsolated { self?.takeRequest(cameForward: false) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeRequest(cameForward: true) }
        }
    }

    /// Keeps the app running for a few minutes after a card goes up, so a "Do it" tap finds it.
    func stayAwakeForCard(minutes: Double = 5) {
        KeepAwake.shared.setOn(true)
        Lab.log("do it: staying awake for the card, audio \(KeepAwake.shared.isOn ? "on" : "off")")
        sleepTimer?.cancel()
        sleepTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard let self, !Task.isCancelled, !self.isRunning else { return }
            KeepAwake.shared.setOn(false)
            Lab.log("do it: no request came, stopped staying awake")
        }
    }

    private func takeRequest(cameForward: Bool) {
        guard !isRunning, let request = DoIt.take() else { return }
        DoIt.post(DoIt.taken)
        Lab.log("do it: took \"\(request.question)\"" + (cameForward ? ", the card opened the app" : "")
            + (request.tapped.map { String(format: ", %.1f s after the tap", Date().timeIntervalSince($0)) } ?? "")
            + (request.stepsSeconds.map { String(format: ", Claude wrote the steps in %.1f s", $0) } ?? ""))
        isRunning = true
        sleepTimer?.cancel()
        KeepAwake.shared.setOn(true)
        Task { [weak self] in
            await self?.run(request, cameForward: cameForward)
        }
    }

    private func run(_ request: DoIt.Request, cameForward: Bool) async {
        let control = PhoneControl.shared
        if cameForward {
            let size = UIScreen.main.bounds.size
            // A swipe right along the bottom edge goes back to the previous app.
            try? await control.swipe(from: CGPoint(x: 40, y: size.height - 3), to: CGPoint(x: size.width - 40, y: size.height - 3), duration: 0.25)
            try? await Task.sleep(for: .seconds(1.2))
        } else {
            // The card closes as it hands over. The run starts once the card isn't in front, or
            // after 0.8 s.
            let size = UIScreen.main.bounds.size
            let waited = Date()
            var seen: [String] = []
            for _ in 0..<8 {
                let front = (try? await control.app(at: CGPoint(x: size.width / 2, y: size.height / 2)))?.bundleID ?? "nothing"
                if seen.last != front { seen.append(front) }
                if front != "dev.alara.phoneuse.chat", !PhoneControl.systemSheets.contains(front), Date().timeIntervalSince(waited) > 0.1 { break }
                try? await Task.sleep(for: .seconds(0.1))
            }
            Lab.log(String(format: "do it: started after %.2f s, in front: ", Date().timeIntervalSince(waited)) + seen.joined(separator: ", "))
        }
        let mark = await control.noted
        let brain = PlanBrain(answer: request.answer, steps: request.steps, log: { Lab.log("do it: \($0)") })
        let started = Date()
        let steps = await Agent(maxSteps: 30, onlyApps: onlyApps).run(goal: request.question, brain: brain) { step in
            if case .wait(0) = step.action { return }
            Lab.log("do it: on \(step.screen.bundleID): \(step.action)" + (step.error.map { ", failed: \($0)" } ?? "")
                + String(format: " [decided in %.2f s, reads ", step.readSeconds) + step.reads.map { String(format: "%.2f", $0) }.joined(separator: " ")
                + String(format: ", act %.2f s]", step.actSeconds))
            if self.showScreens {
                let fields = step.screen.visible.filter { (["searchfield", "textfield", "button", "key"].contains($0.typeName) || $0.center.y < 200) && !$0.text.contains("→") }
                Lab.log("do it: fields: " + fields.map { "\($0.typeName) \($0.label ?? "-") [\($0.value ?? "-")] at \(Int($0.center.x)),\(Int($0.center.y))\($0.focused ? " focused" : "")" }.joined(separator: "; "))
            }
        }
        // Ending the session turns Automation Mode off, which takes its overlay off the screen.
        await control.stop()
        let lines = await control.log.suffix(max(0, await control.noted - mark))
        for line in lines where line.contains("uthoriz") || line.contains("Automation") || line.contains("session closed") {
            Lab.log("do it: control: \(line)")
        }
        // In a test, a run that stopped shows what was on the screen it stopped on.
        if onlyApps != nil, case .fail = steps.last?.action, let screen = steps.last?.screen {
            Lab.log("do it: screen it stopped on, \(screen.bundleID):\n" + ModelBrain.describe(screen, numbered: false))
        }
        let last = steps.last?.action
        Lab.log("do it: finished in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(steps.count) steps")
        await report(last)
        // A test's fence and screen logging are for that one run.
        onlyApps = nil
        showScreens = false
        isRunning = false
        stayAwakeForCard(minutes: 2)
    }

    /// Tells Alara how it went in a short notification.
    private func report(_ action: AgentAction?) async {
        let content = UNMutableNotificationContent()
        content.title = "Claude Phone"
        switch action {
        case .done(let message): content.body = message
        case .fail(let reason): content.body = "Stopped: \(reason)"
        default: content.body = "Stopped"
        }
        let request = UNNotificationRequest(identifier: "doit-\(UUID().uuidString)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
