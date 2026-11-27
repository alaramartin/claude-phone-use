import UIKit
import UserNotifications
import UserNotificationsUI

/// The chat card. iOS shows it inside an expanded notification, over whatever
/// app is in front: the character and a text field with the keyboard at the
/// top, and the conversation under them, newest at the bottom. The answers are
/// worked out here, from the screenshot that came with the notification.
final class ChatViewController: UIViewController, UNNotificationContentExtension, UITextFieldDelegate {
    private let character = CharacterView(frame: .zero)
    private let field = UITextField()
    private let thread = UIScrollView()
    private var entries: [(question: UILabel, answer: UILabel)] = []
    private let ink = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
    private let cream = UIColor(red: 0.98, green: 0.976, blue: 0.96, alpha: 1)
    private let orange = UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    /// Height of the character and the field.
    private let header: CGFloat = 64
    /// The card's tallest. On a 402 x 874 phone with the keyboard up this
    /// leaves the card clear of the keyboard.
    private let maximumHeight: CGFloat = 360

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = cream

        character.showsTile = false
        character.isSteady = true
        view.addSubview(character)

        thread.showsVerticalScrollIndicator = true
        thread.alwaysBounceVertical = false
        thread.keyboardDismissMode = .none
        view.addSubview(thread)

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

        preferredContentSize = CGSize(width: view.bounds.width, height: header)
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
    /// When the current answer's first words arrived.
    private var firstWords: Date?

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        let screenshot = content.attachments.first { $0.identifier == "screen" }?.url
        let askID = content.userInfo[ScreenDrop.askIDKey] as? String
        let brain = Brain(askID: askID, imageURL: screenshot, log: { NSLog("PhoneUseChat %@", $0) })
        self.brain = brain
        Task.detached { NSLog("PhoneUseChat model %@", Brain.modelState) }
        Task {
            switch await brain.readScreen() {
            case .handed(let text, let waited):
                NSLog("PhoneUseChat screen text handed over after %.2f s, %d characters", waited, text.count)
            case .recognized(let text, let seconds):
                NSLog("PhoneUseChat read %d characters here in %.2f s", text.count, seconds)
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
        thread.frame = CGRect(x: 0, y: header, width: width, height: max(0, view.bounds.height - header))
        layoutThread(width: width)
    }

    /// Lays the entries out top to bottom and returns the height they need.
    @discardableResult
    private func layoutThread(width: CGFloat) -> CGFloat {
        let textWidth = width - 28
        var y: CGFloat = 2
        for (index, entry) in entries.enumerated() {
            if index > 0 { y += 14 }
            let asked = entry.question.sizeThatFits(CGSize(width: textWidth, height: 10_000)).height
            entry.question.frame = CGRect(x: 16, y: y, width: textWidth, height: asked)
            y += asked + 6
            let said = entry.answer.sizeThatFits(CGSize(width: textWidth, height: 10_000)).height
            entry.answer.frame = CGRect(x: 16, y: y, width: textWidth, height: said)
            y += said
        }
        y += 14
        thread.contentSize = CGSize(width: width, height: y)
        return y
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let question = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !answering else { return false }
        textField.text = ""
        let entry = addEntry(question)
        guard let brain else {
            show("I didn't get a picture of the screen. Close this and try again.", in: entry)
            return false
        }
        show("…", in: entry)
        answering = true
        let started = Date()
        firstWords = nil
        Task { @MainActor in
            let answer = await brain.ask(question) { [weak self] sofar in
                guard let self, !sofar.isEmpty else { return }
                if self.firstWords == nil {
                    self.firstWords = Date()
                    NSLog("PhoneUseChat first words after %.2f s", Date().timeIntervalSince(started))
                }
                self.show(sofar, in: entry)
            }
            self.answering = false
            self.show(answer, in: entry)
            self.focusField()
            let first = self.firstWords.map { String(format: "%.2f s", $0.timeIntervalSince(started)) } ?? "none streamed"
            NSLog("PhoneUseChat answered in %.2f s, first words %@", Date().timeIntervalSince(started), first)
        }
        return false
    }

    private func addEntry(_ question: String) -> UILabel {
        let asked = UILabel()
        asked.numberOfLines = 0
        asked.font = .systemFont(ofSize: 13, weight: .semibold)
        asked.textColor = ink.withAlphaComponent(0.55)
        asked.text = question
        let answer = UILabel()
        answer.numberOfLines = 0
        answer.font = .systemFont(ofSize: 15)
        answer.textColor = ink
        thread.addSubview(asked)
        thread.addSubview(answer)
        entries.append((asked, answer))
        return answer
    }

    /// Puts `text` in an answer, grows the card up to its tallest and keeps
    /// the newest entry in view.
    private func show(_ text: String, in answer: UILabel) {
        answer.text = text
        let width = view.bounds.width
        let needed = layoutThread(width: width)
        let height = min(header + needed, maximumHeight)
        preferredContentSize = CGSize(width: width, height: height)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let bottom = max(0, thread.contentSize.height - thread.bounds.height)
        thread.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }
}
