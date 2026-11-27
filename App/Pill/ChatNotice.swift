import UIKit
import UserNotifications

/// Raises the chat overlay: a notification whose expanded form is the chat
/// view, which answers questions on its own. A local server hears what was
/// asked and answered there while the app is running.
final class ChatNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ChatNotice()

    static let category = "phoneuse.chat"
    private var server: ChatLink.Server?
    private let shown = ScreenLink.Sender(channel: "dev.alara.phoneuse.chat.shown")
    private var chatState: ScreenLink.Receiver?

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [], options: [])
        ])
        chatState = ScreenLink.Receiver(channel: ChatLink.stateChannel) { value in
            Lab.log("chat: \(value == 1 ? "opened" : "closed")")
            ScreenTracker.shared.setChatOpen(value == 1)
        }
        let server = ChatLink.Server { question, answer in
            DispatchQueue.main.async {
                Lab.log("chat: asked \u{201C}\(question)\u{201D}, reply: \(answer)")
                Task { @MainActor in WindowPill.shared.close() }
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

    /// Shows the banner that expands into the chat. A screenshot goes with
    /// it as an attachment, for the chat to answer questions about. iOS moves
    /// an attachment's file, so the banner gets a copy.
    func show(screenshot: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "Claude"
        content.body = "Ask about this"
        content.categoryIdentifier = Self.category
        if let screenshot, let attachment = Self.attachment(copying: screenshot) {
            content.attachments = [attachment]
        }
        let request = UNNotificationRequest(identifier: "phoneuse.chat.current", content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.add(request) { error in
            Lab.log("chat: banner shown, error=\(error.map { "\($0)" } ?? "none")")
            guard error == nil else { return }
            // Whatever opens the banner for the user listens for this. It is
            // only said when iOS will really put a banner on screen.
            center.getNotificationSettings { settings in
                guard settings.authorizationStatus == .authorized, settings.alertSetting == .enabled,
                    settings.alertStyle != .none
                else {
                    Lab.log("chat: banners are off for this app, so nothing will open it")
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    self.shown.send(UInt64(Date().timeIntervalSince1970))
                }
            }
        }
    }

    /// Posts a plain banner that is not the chat, standing in for another
    /// app's notification when testing what opens the chat.
    func showOther() {
        let content = UNMutableNotificationContent()
        content.title = "Someone else"
        content.body = "A message that is not the chat"
        let request = UNNotificationRequest(identifier: "phoneuse.other.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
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
}
