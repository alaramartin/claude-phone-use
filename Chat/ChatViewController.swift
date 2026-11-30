import UIKit
import UserNotifications
import UserNotificationsUI

/// The chat card. iOS shows it inside an expanded notification, over whatever
/// app is in front: the character and a text field with the keyboard at the
/// top, and the conversation under them, newest at the bottom. When Alara is
/// signed in to claude.ai, the conversation is her claude.ai chat, with the
/// screenshot attached to the first message (`ClaudePage`). Otherwise Apple's
/// on-device model answers here from the screenshot's text (`Brain`).
final class ChatViewController: UIViewController, UNNotificationContentExtension, UITextFieldDelegate {
    private let character = CharacterView(frame: .zero)
    private let field = UITextField()
    private let thread = UIScrollView()
    private var entries: [(question: UILabel, answer: UILabel, copy: UIButton, doIt: UIButton, act: UIButton)] = []
    private let ink = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
    private let cream = UIColor(red: 0.98, green: 0.976, blue: 0.96, alpha: 1)
    private let orange = UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    /// Height of the character and the field.
    private let header: CGFloat = 64
    /// The card's tallest. On a 402 x 874 phone with the keyboard up this
    /// leaves the card clear of the keyboard.
    private let maximumHeight: CGFloat = 360

    /// Where this card's questions go, picked at the first question.
    private enum Route { case claude, device }
    private var route: Route?
    private let page = ClaudePage()
    private var screenshot: URL?
    /// Attaching the screenshot to claude.ai's composer, started once the
    /// page is ready.
    private var attaching: Task<Void, Never>?
    /// Actions picked for claude.ai's answers, by answer index.
    private var webActions: [Int: AnswerAction] = [:]
    private var webHeight: CGFloat = 0
    private var claudeAnswers = 0
    /// Whether this card has sent claude.ai a question yet.
    private var claudeAsked = false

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

        page.webView.isHidden = true
        view.addSubview(page.webView)
        connectPage()
        page.load()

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
            cardLog("PhoneUseChat field did not take focus")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.focusField(tries: tries - 1) }
    }

    private var brain: Brain?
    private var answering = false
    /// Waits for claude.ai's answer to the steps request.
    private var stepsWaiter: CheckedContinuation<String?, Never>?
    /// When the current answer's first words arrived.
    private var firstWords: Date?
    /// The request that picks an action for the latest answer. A new
    /// question cancels it, so it never holds up an answer.
    private var picking: Task<Void, Never>?

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        let screenshot = content.attachments.first { $0.identifier == "screen" }?.url
        self.screenshot = screenshot
        attachWhenReady()
        let askID = content.userInfo[ScreenDrop.askIDKey] as? String
        let brain = Brain(askID: askID, imageURL: screenshot, log: { cardLog("PhoneUseChat %@", $0) })
        self.brain = brain
        Task.detached { cardLog("PhoneUseChat model %@", Brain.modelState) }
        Task {
            switch await brain.readScreen() {
            case .handed(let text, let waited):
                cardLog("PhoneUseChat screen text handed over after %.2f s, %d characters", waited, text.count)
            case .recognized(let text, let seconds):
                cardLog("PhoneUseChat read %d characters here in %.2f s", text.count, seconds)
            case .noPicture:
                cardLog("PhoneUseChat no screenshot came with the notification")
            case .failed(let reason):
                cardLog("PhoneUseChat reading failed: %@", reason)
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
        page.webView.frame = thread.frame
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
            if !entry.copy.isHidden {
                entry.copy.frame = CGRect(x: 16, y: y + 2, width: 64, height: 26)
                entry.doIt.frame = CGRect(x: 80, y: y + 2, width: 60, height: 26)
                if !entry.act.isHidden {
                    let size = entry.act.sizeThatFits(CGSize(width: textWidth - 124, height: 26))
                    entry.act.frame = CGRect(x: 140, y: y + 2, width: min(size.width, textWidth - 124), height: 26)
                }
                y += 28
            }
        }
        y += 14
        thread.contentSize = CGSize(width: width, height: y)
        return y
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let question = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !answering else { return false }
        textField.text = ""
        switch route {
        case .claude:
            askClaude(question)
        case .device:
            askDevice(question)
        case nil:
            pickRoute(for: question)
        }
        return false
    }

    /// Sends the first question to claude.ai when the page is ready for it,
    /// and to the on-device model when it isn't, waiting while it loads.
    private func pickRoute(for question: String) {
        answering = true
        let waiting: UILabel? = page.state == .loading ? addEntry(question) : nil
        if let waiting { show("…", in: waiting) }
        Task { @MainActor in
            let state = await page.settled()
            cardLog("PhoneUseChat first question goes to %@", state == .ready ? "claude.ai" : "the on-device model (\(state))")
            answering = false
            if state == .ready {
                route = .claude
                if waiting != nil { clearThread() }
                askClaude(question)
            } else {
                route = .device
                askDevice(question, in: waiting)
            }
        }
    }

    private func askDevice(_ question: String, in waiting: UILabel? = nil) {
        let entry = waiting ?? addEntry(question)
        guard let brain else {
            show("I didn't get a picture of the screen. Close this and try again.", in: entry)
            return
        }
        show("…", in: entry)
        picking?.cancel()
        picking = nil
        answering = true
        let started = Date()
        firstWords = nil
        Task { @MainActor in
            let answer = await brain.ask(question) { [weak self] sofar in
                guard let self, !sofar.isEmpty else { return }
                if self.firstWords == nil {
                    self.firstWords = Date()
                    cardLog("PhoneUseChat first words after %.2f s", Date().timeIntervalSince(started))
                }
                self.show(sofar, in: entry)
            }
            self.answering = false
            self.finish(answer, in: entry)
            self.focusField()
            let first = self.firstWords.map { String(format: "%.2f s", $0.timeIntervalSince(started)) } ?? "none streamed"
            cardLog("PhoneUseChat answered in %.2f s, first words %@", Date().timeIntervalSince(started), first)
            if answer.fromModel, !answer.text.isEmpty {
                self.pickAction(question: question, answer: answer.text, brain: brain, in: entry)
            }
        }
    }

    // MARK: claude.ai

    private func connectPage() {
        page.onState = { [weak self] state in
            cardLog("PhoneUseChat claude.ai is %@", "\(state)")
            guard let self else { return }
            if state == .ready { self.attachWhenReady() }
        }
        page.onHeight = { [weak self] height in
            guard let self, self.route == .claude else { return }
            self.webHeight = height
            self.fitCard()
        }
        page.onAnswer = { [weak self] index, question, text in
            guard let self else { return }
            self.answering = false
            self.claudeAnswers += 1
            if let waiter = self.stepsWaiter {
                self.stepsWaiter = nil
                waiter.resume(returning: text)
                return
            }
            let status = Draft.put(text)
            cardLog("PhoneUseChat claude.ai answer %d finished, %d characters, kept for the keyboard with status %d", index, text.count, status)
            self.pickWebAction(question: question, answer: text, index: index)
        }
        page.onFailed = { [weak self] index, why in
            cardLog("PhoneUseChat claude.ai gave no answer to %d: %@", index, why)
            self?.answering = false
            if let waiter = self?.stepsWaiter {
                self?.stepsWaiter = nil
                waiter.resume(returning: nil)
            }
        }
        page.onCopy = { _, text in
            UIPasteboard.general.string = text
            cardLog("PhoneUseChat copied %d characters of claude.ai's answer", text.count)
        }
        page.onAction = { [weak self] index in
            guard let self, let action = self.webActions[index] else { return }
            Task { @MainActor in
                if let done = await ActionRunner.run(action, from: self) { self.page.setAction(done, at: index) }
            }
        }
        page.onDoIt = { [weak self] _, question, answer in
            self?.doIt(question: question, answer: answer)
        }
        page.onOpen = { [weak self] url in
            guard let self else { return }
            Task { @MainActor in _ = await ActionRunner.run(.link(url), from: self) }
        }
    }

    /// Attaches the screenshot to claude.ai's composer once the page is ready
    /// and the screenshot is here, so it uploads while Alara types.
    private func attachWhenReady() {
        guard attaching == nil, page.state == .ready, let screenshot else { return }
        attaching = Task { @MainActor in
            let started = Date()
            guard let image = Self.jpeg(from: screenshot) else {
                cardLog("PhoneUseChat screenshot could not be read for claude.ai")
                return
            }
            let result = await page.attach(image, name: "screen.jpg", type: "image/jpeg")
            cardLog("PhoneUseChat screenshot attached to claude.ai: %@ (%@), %d bytes, %.2f s",
                result.ok ? "yes" : "no", result.detail, image.count, Date().timeIntervalSince(started))
        }
    }

    private static func jpeg(from url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            cardLog("PhoneUseChat screenshot file unreadable (scoped %@): %@ at %@", scoped ? "yes" : "no",
                "\(error)", url.path)
            return nil
        }
        guard let image = UIImage(data: data) else {
            cardLog("PhoneUseChat screenshot file has %d bytes that aren't an image", data.count)
            return nil
        }
        return image.jpegData(compressionQuality: 0.85)
    }

    private func askClaude(_ question: String) {
        answering = true
        page.webView.isHidden = false
        thread.isHidden = true
        picking?.cancel()
        picking = nil
        let started = Date()
        Task { @MainActor in
            await attaching?.value
            if let why = await page.ask(question, first: !claudeAsked) {
                cardLog("PhoneUseChat claude.ai didn't take the question: %@", why)
                answering = false
                if claudeAnswers == 0 {
                    route = .device
                    page.webView.isHidden = true
                    thread.isHidden = false
                    askDevice(question)
                }
                return
            }
            claudeAsked = true
            cardLog("PhoneUseChat question sent to claude.ai in %.2f s", Date().timeIntervalSince(started))
            focusField()
        }
    }

    private func pickWebAction(question: String, answer: String, index: Int) {
        guard let brain else { return }
        picking = Task { @MainActor [weak self] in
            let screenText: String
            switch await brain.readScreen() {
            case .handed(let text, _), .recognized(let text, _): screenText = text
            case .noPicture, .failed: screenText = ""
            }
            let action = await ActionPicker.pick(question: question, answer: answer, screenText: screenText)
            cardLog("PhoneUseChat action %@ picked for claude.ai's answer", action?.label ?? "none")
            guard let self, !Task.isCancelled, let action else { return }
            self.webActions[index] = action
            self.page.setAction(action.label, at: index)
        }
    }

    /// Sizes the card to claude.ai's thread, up to its tallest.
    private func fitCard() {
        let width = view.bounds.width
        let height = min(header + webHeight, maximumHeight)
        preferredContentSize = CGSize(width: width, height: height)
        view.setNeedsLayout()
    }

    private func clearThread() {
        for entry in entries {
            [entry.question, entry.answer, entry.copy, entry.doIt, entry.act].forEach { $0.removeFromSuperview() }
        }
        entries = []
        layoutThread(width: view.bounds.width)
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
        let copy = UIButton(type: .system)
        copy.isHidden = true
        copy.tintColor = orange
        copy.contentHorizontalAlignment = .left
        let doIt = UIButton(type: .system)
        doIt.isHidden = true
        doIt.tintColor = orange
        doIt.contentHorizontalAlignment = .left
        let act = UIButton(type: .system)
        act.isHidden = true
        act.tintColor = orange
        act.contentHorizontalAlignment = .left
        thread.addSubview(asked)
        thread.addSubview(answer)
        thread.addSubview(copy)
        thread.addSubview(doIt)
        thread.addSubview(act)
        entries.append((asked, answer, copy, doIt, act))
        return answer
    }

    /// Asks the model, after the answer is shown, whether the answer comes
    /// with an action, and if so puts its button next to Copy.
    private func pickAction(question: String, answer: String, brain: Brain, in label: UILabel) {
        picking = Task { @MainActor [weak self] in
            let started = Date()
            let screenText: String
            switch await brain.readScreen() {
            case .handed(let text, _), .recognized(let text, _): screenText = text
            case .noPicture, .failed: screenText = ""
            }
            let action = await ActionPicker.pick(question: question, answer: answer, screenText: screenText)
            cardLog("PhoneUseChat action %@ picked in %.2f s", action?.label ?? "none", Date().timeIntervalSince(started))
            guard let self, !Task.isCancelled, let action,
                let button = self.entries.first(where: { $0.answer === label })?.act
            else { return }
            self.setCopyTitle(action.label, on: button)
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                Task { @MainActor in
                    if let done = await ActionRunner.run(action, from: self) {
                        self.setCopyTitle(done, on: button)
                        self.view.setNeedsLayout()
                    }
                }
            }, for: .touchUpInside)
            button.isHidden = false
            self.show(answer, in: label)
        }
    }

    /// Shows the finished reply. When it is the model's answer, it gets a Copy
    /// button and becomes the text the Claude keyboard types.
    private func finish(_ reply: Brain.Reply, in answer: UILabel) {
        if reply.fromModel, !reply.text.isEmpty,
            let entry = entries.first(where: { $0.answer === answer })
        {
            let copy = entry.copy
            setCopyTitle("Do it", on: entry.doIt)
            let question = entry.question.text ?? ""
            entry.doIt.addAction(UIAction { [weak self] _ in
                self?.doIt(question: question, answer: reply.text)
            }, for: .touchUpInside)
            entry.doIt.isHidden = false
            let status = Draft.put(reply.text)
            cardLog("PhoneUseChat answer kept for the keyboard with status %d", status)
            setCopyTitle("Copy", on: copy)
            copy.addAction(UIAction { [weak self, weak copy] _ in
                guard let self, let copy else { return }
                self.copyAnswer(reply.text, from: copy)
            }, for: .touchUpInside)
            copy.isHidden = false
        }
        show(reply.text, in: answer)
    }

    /// Hands the question to the app, which carries it out on the screen behind the card. When
    /// the app is running it takes the request at once and the card closes; otherwise the card
    /// opens the app, which takes the request as it comes forward.
    /// What the card asks claude.ai for when Do it is tapped on one of its answers. The card's
    /// thread shows only "Do it".
    static let stepsNote = """
        List the steps to do that on my iPhone, one per line and nothing else, each in one of these forms: \
        open <app name>, tap <words shown on the screen>, type <text>, scroll down, scroll up, go back, \
        go home, wait 1. Leave out a last tap that sends, posts, pays or deletes.
        """

    /// Asks claude.ai for the steps and returns them, or nil when it gave none within 40 s.
    private func claudeSteps() async -> [String]? {
        guard route == .claude, claudeAsked, !answering else { return nil }
        answering = true
        if let why = await page.ask("Do it", first: false, note: Self.stepsNote) {
            cardLog("PhoneUseChat claude.ai didn't take the steps request: %@", why)
            answering = false
            return nil
        }
        let text: String? = await withCheckedContinuation { continuation in
            stepsWaiter = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in
                guard let self, let waiter = self.stepsWaiter else { return }
                self.stepsWaiter = nil
                waiter.resume(returning: nil)
            }
        }
        guard let text else { return nil }
        let steps = Self.steps(in: text)
        cardLog("PhoneUseChat claude.ai wrote %d steps", steps.count)
        return steps.isEmpty ? nil : steps
    }

    /// One step per line, without list numbers, bullets or a closing period.
    static func steps(in text: String) -> [String] {
        text.components(separatedBy: .newlines).map { line in
            var step = line.trimmingCharacters(in: .whitespaces)
            while let first = step.first, first.isNumber || "-*•.)".contains(first) || first == " " { step.removeFirst() }
            return step.trimmingCharacters(in: CharacterSet(charactersIn: " .`"))
        }.filter { !$0.isEmpty }.prefix(12).map { $0 }
    }

    private func doIt(question: String, answer: String) {
        let tapped = Date()
        Task { @MainActor in
            let steps = await claudeSteps()
            let written = Date()
            handOver(DoIt.Request(question: question, answer: answer, created: written, steps: steps,
                                  tapped: tapped, stepsSeconds: steps == nil ? nil : written.timeIntervalSince(tapped)))
        }
    }

    private func handOver(_ request: DoIt.Request) {
        let status = DoIt.put(request)
        DoIt.post(DoIt.waiting)
        cardLog("PhoneUseChat do it handed over with status %d", status)
        Task { @MainActor in
            let taken = await DoIt.wait(for: DoIt.taken, seconds: 1.0)
            cardLog("PhoneUseChat do it taken by the running app: %@", taken ? "yes" : "no, opening it")
            if taken {
                extensionContext?.dismissNotificationContentExtension()
            } else {
                extensionContext?.performNotificationDefaultAction()
            }
        }
    }

    private func copyAnswer(_ text: String, from button: UIButton) {
        UIPasteboard.general.string = text
        let held = UIPasteboard.general.string == text
        cardLog("PhoneUseChat copied %d characters, pasteboard holds them: %@", text.count, held ? "yes" : "no")
        setCopyTitle("Copied", on: button)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak button] in
            guard let self, let button else { return }
            self.setCopyTitle("Copy", on: button)
        }
    }

    private func setCopyTitle(_ title: String, on button: UIButton) {
        let text = NSAttributedString(
            string: title, attributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: orange])
        UIView.performWithoutAnimation {
            button.setAttributedTitle(text, for: .normal)
            button.layoutIfNeeded()
        }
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
