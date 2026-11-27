import UIKit
import UserNotifications

/// Raises the chat overlay: a notification whose expanded form is the chat
/// view, and the local server that answers what is typed into it.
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
        if let mark = Self.markAttachment() {
            content.attachments = [mark]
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

    /// A picture of the character for the banner's thumbnail. It also marks
    /// the banner as this app's, so that whatever opens the banner for the
    /// user can look for it first and leave every other banner alone.
    private static func markAttachment() -> UNNotificationAttachment? {
        let side = 120
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        Mascot.draw(in: context, side: side, time: 0.5, tile: true, steady: true)
        guard let image = context.makeImage(), let data = UIImage(cgImage: image).pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-mark-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            return try UNNotificationAttachment(identifier: "mark", url: url)
        } catch {
            Lab.log("chat: mark not attached: \(error.localizedDescription)")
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
