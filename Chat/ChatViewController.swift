import UIKit
import UserNotifications
import UserNotificationsUI

/// The chat overlay. iOS shows it inside an expanded notification, over
/// whatever app is in front: the character, a text field with the keyboard,
/// and the reply. The answers are worked out here, from the screenshot that
/// came with the notification.
final class ChatViewController: UIViewController, UNNotificationContentExtension, UITextFieldDelegate {
    private let character = CharacterView(frame: .zero)
    private let prompt = UILabel()
    private let reply = UILabel()
    private let field = UITextField()
    private let ink = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
    private let cream = UIColor(red: 0.98, green: 0.976, blue: 0.96, alpha: 1)
    private let orange = UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = cream

        character.showsTile = false
        character.isSteady = true
        view.addSubview(character)

        prompt.numberOfLines = 0
        prompt.font = .systemFont(ofSize: 13, weight: .semibold)
        prompt.textColor = ink.withAlphaComponent(0.55)
        prompt.isHidden = true
        view.addSubview(prompt)

        reply.numberOfLines = 0
        reply.font = .systemFont(ofSize: 15)
        reply.textColor = ink
        reply.isHidden = true
        view.addSubview(reply)

        field.backgroundColor = .white
        field.layer.cornerRadius = 18
        field.layer.cornerCurve = .continuous
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        field.leftViewMode = .always
        field.font = .systemFont(ofSize: 16)
        field.textColor = ink
        field.tintColor = orange
        field.attributedPlaceholder = NSAttributedString(
            string: "Ask about this", attributes: [.foregroundColor: ink.withAlphaComponent(0.4)])
        field.returnKeyType = .send
        field.delegate = self
        view.addSubview(field)

        preferredContentSize = CGSize(width: view.bounds.width, height: 64)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focusField()
    }

    /// Puts the cursor in the field, trying again for a moment while the card
    /// is still settling on screen.
    private func focusField(tries: Int = 12) {
        guard !field.isFirstResponder else { return }
        if view.window != nil, field.becomeFirstResponder() { return }
        guard tries > 1 else {
            NSLog("PhoneUseChat field did not take focus")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.focusField(tries: tries - 1) }
    }

    private var brain: Brain?
    private var answering = false

    func didReceive(_ notification: UNNotification) {
        let screenshot = notification.request.content.attachments.first { $0.identifier == "screen" }?.url
        let screenText = notification.request.content.userInfo[ScreenReader.userInfoKey] as? String
        let brain = Brain(screenText: screenText, imageURL: screenshot, log: { NSLog("PhoneUseChat %@", $0) })
        self.brain = brain
        NSLog("PhoneUseChat model %@", Brain.modelState)
        Task {
            switch await brain.readScreen() {
            case .given(let text):
                NSLog("PhoneUseChat screen text came with the notification, %d characters", text.count)
            case .recognized(let text, let seconds):
                NSLog("PhoneUseChat read %d characters in %.2f s", text.count, seconds)
            case .noPicture:
                NSLog("PhoneUseChat no screenshot came with the notification")
            case .failed(let reason):
                NSLog("PhoneUseChat reading failed: %@", reason)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.focusField() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        character.frame = CGRect(x: 14, y: 10, width: 44, height: 44)
        field.frame = CGRect(x: 68, y: 13, width: width - 82, height: 38)
        let asked = prompt.isHidden ? 0 : prompt.sizeThatFits(CGSize(width: width - 28, height: 1000)).height
        prompt.frame = CGRect(x: 16, y: 66, width: width - 28, height: asked)
        let replySize = reply.sizeThatFits(CGSize(width: width - 28, height: 1000))
        reply.frame = CGRect(x: 16, y: 66 + asked + (asked > 0 ? 6 : 0), width: width - 28, height: replySize.height)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let question = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !answering else { return false }
        textField.text = ""
        prompt.text = question
        prompt.isHidden = false
        show("…")
        guard let brain else {
            show("I didn't get a picture of the screen. Close this and try again.")
            return false
        }
        answering = true
        let started = Date()
        Task { @MainActor in
            let answer = await brain.ask(question) { [weak self] sofar in
                if !sofar.isEmpty { self?.show(sofar) }
            }
            self.answering = false
            self.show(answer)
            NSLog("PhoneUseChat answered in %.2f s", Date().timeIntervalSince(started))
        }
        return false
    }

    private func show(_ text: String) {
        reply.text = text
        reply.isHidden = false
        let width = view.bounds.width - 28
        let asked = prompt.sizeThatFits(CGSize(width: width, height: 1000)).height
        let size = reply.sizeThatFits(CGSize(width: width, height: 1000))
        preferredContentSize = CGSize(width: view.bounds.width, height: 66 + asked + 6 + size.height + 14)
        view.setNeedsLayout()
    }
}
