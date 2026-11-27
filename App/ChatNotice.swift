import UIKit
import UserNotifications

/// Raises the chat card: a notification whose expanded form is the Chat
/// extension's view, which answers questions on its own.
final class ChatNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ChatNotice()

    static let category = "phoneuse.chat"

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [], options: [])
        ])
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Self.openHandedLink()
        }
    }

    /// Opens a link the chat card handed over, when it brought the app
    /// forward to open it.
    static func openHandedLink() {
        guard let url = Handoff.take() else { return }
        if let action = AnswerAction(handoff: url), let kind = action.entityType {
            Lab.log("chat: adding \(url.host ?? "") from the card")
            Task { @MainActor in
                let allowed = await AnswerSaver.requestAccess(for: kind)
                Lab.log("chat: access allowed=\(allowed)")
                if allowed { Lab.log("chat: \(AnswerSaver.save(action))") }
            }
            return
        }
        Lab.log("chat: opening a link from the card (\(url.scheme ?? ""))")
        UIApplication.shared.open(url) { opened in
            Lab.log("chat: link opened=\(opened)")
        }
    }

    /// Asks for permission to show notifications. iOS only asks while the
    /// app is on screen.
    func requestAccess() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            Lab.log("notifications allowed=\(granted)")
        }
    }

    /// Shows the banner that expands into the chat. A screenshot goes with
    /// it as an attachment, for the chat to answer questions about. iOS moves
    /// an attachment's file, so the banner gets a copy. `askID` names the
    /// keychain item the screen text will arrive in.
    func show(screenshot: URL? = nil, askID: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "Claude"
        content.body = "Ask about this"
        content.categoryIdentifier = Self.category
        if let askID {
            content.userInfo = [ScreenDrop.askIDKey: askID]
        }
        if let screenshot, let attachment = Self.attachment(copying: screenshot) {
            content.attachments = [attachment]
        }
        let request = UNNotificationRequest(identifier: "phoneuse.chat.current", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            Lab.log("chat: banner shown, error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    private static func attachment(copying file: URL) -> UNNotificationAttachment? {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("chat-screen-\(UUID().uuidString).png")
        do {
            try FileManager.default.copyItem(at: file, to: copy)
            return try UNNotificationAttachment(
                identifier: "screen", url: copy, options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: true])
        } catch {
            Lab.log("chat: screenshot not attached: \(error.localizedDescription)")
            return nil
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Self.openHandedLink()
        completionHandler()
    }
}
