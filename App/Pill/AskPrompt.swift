import UIKit
import UserNotifications

/// Raises a system prompt with a text field over whatever app is open, and
/// receives what was typed into it.
final class AskPrompt: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AskPrompt()

    private let category = "phoneuse.ask"
    private let action = "phoneuse.ask.text"
    private var dropPoint: CGPoint?

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let ask = UNTextInputNotificationAction(
            identifier: action, title: "Ask Claude", options: [],
            textInputButtonTitle: "Send", textInputPlaceholder: "Ask about this")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [ask], intentIdentifiers: [], options: [])
        ])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Lab.log("prompt permission granted=\(granted) error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    /// Shows the prompt for something the character was dropped on.
    func ask(about point: CGPoint) {
        dropPoint = point
        let content = UNMutableNotificationContent()
        content.title = "Ask Claude"
        content.body = "Hold this to type a question about what you dropped me on."
        content.categoryIdentifier = category
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: "phoneuse.ask.current", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            Lab.log("prompt shown for (\(Int(point.x)), \(Int(point.y))) error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    private func reply(to question: String) {
        let answer = Self.scriptedReply(to: question)
        Lab.log("reply: \(answer)")
        FloatingCharacter.shared.say(answer)

        let content = UNMutableNotificationContent()
        content.title = "Claude"
        content.body = answer
        content.categoryIdentifier = category
        let request = UNNotificationRequest(identifier: "phoneuse.reply.current", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func scriptedReply(to question: String) -> String {
        let lowered = question.lowercased()
        if lowered.contains("explain") {
            return "It says the plan changed and they'd like an answer today."
        }
        if lowered.contains("respon") || lowered.contains("reply") || lowered.contains("write") {
            return "How about: \u{201C}Sounds good, see you at 7!\u{201D}"
        }
        return "Got it: \u{201C}\(question)\u{201D}. I'm on scripted replies for now."
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let typed = response as? UNTextInputNotificationResponse {
            let point = dropPoint.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none"
            Lab.log("asked \u{201C}\(typed.userText)\u{201D} about drop \(point) appState=\(UIApplication.shared.applicationState.rawValue)")
            reply(to: typed.userText)
        } else {
            Lab.log("prompt action \(response.actionIdentifier)")
        }
        completionHandler()
    }
}
