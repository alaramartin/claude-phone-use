import UIKit
import UserNotifications

/// Raises the chat overlay: a notification whose expanded form is the chat
/// view, and the local server that answers what is typed into it.
final class ChatNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ChatNotice()

    static let category = "phoneuse.chat"
    private var server: ChatLink.Server?
    private let shown = ScreenLink.Sender(channel: "dev.alara.phoneuse.chat.shown")

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [], options: [])
        ])
        let server = ChatLink.Server { question, answer in
            DispatchQueue.main.async {
                let reply = ScriptedReplies.reply(to: question)
                Lab.log("chat: asked \u{201C}\(question)\u{201D}, reply: \(reply)")
                Task { @MainActor in WindowPill.shared.close() }
                answer(reply)
            }
        }
        do {
            try server.start()
            self.server = server
        } catch {
            Lab.log("chat: server failed to start: \(error)")
        }
    }

    /// Asks for permission to show notifications. iOS only asks while the
    /// app is on screen.
    func requestAccess() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            Lab.log("notifications allowed=\(granted)")
        }
    }

    /// Shows the banner that expands into the chat.
    func show() {
        let content = UNMutableNotificationContent()
        content.title = "Claude"
        content.body = "Ask about this"
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: "phoneuse.chat.current", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            Lab.log("chat: banner shown, error=\(error.map { "\($0)" } ?? "none")")
            // Whatever opens the banner for the user listens for this.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                self.shown.send(UInt64(Date().timeIntervalSince1970))
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }
}
