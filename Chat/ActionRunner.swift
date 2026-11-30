import UIKit
import UserNotificationsUI

/// Carries out an answer's action from the chat card, after the user taps its
/// button. Links open in their app, where the user sends or saves. Reminders
/// and calendar events are added here when the app already has access, and
/// otherwise by the app, which asks for it.
enum ActionRunner {
    /// Runs `action` and returns a short word for the button when it is
    /// done here, such as "Reminder added", or nil when another app took over.
    @MainActor
    static func run(_ action: AnswerAction, from controller: UIViewController) async -> String? {
        if let kind = action.entityType {
            if AnswerSaver.hasAccess(for: kind) { return AnswerSaver.save(action) }
            cardLog("PhoneUseChat no access here yet, so the app adds it")
            guard let url = action.handoffURL else { return "Couldn't add it" }
            hand(url, from: controller)
            return nil
        }
        guard let url = action.url else { return "Couldn't open" }
        let context = controller.extensionContext
        let opened = await withCheckedContinuation { done in
            guard let context else { return done.resume(returning: false) }
            context.open(url) { done.resume(returning: $0) }
        }
        cardLog("PhoneUseChat opening %@ from the card: %@", url.scheme ?? "", opened ? "worked" : "refused")
        if !opened { hand(url, from: controller) }
        return nil
    }

    /// Gives `url` to the app and brings the app forward to act on it.
    @MainActor
    private static func hand(_ url: URL, from controller: UIViewController) {
        let status = Handoff.put(url)
        cardLog("PhoneUseChat %@ handed to the app with status %d", url.scheme ?? "", status)
        controller.extensionContext?.performNotificationDefaultAction()
    }
}
