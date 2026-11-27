import UIKit

/// The Claude keyboard. It shows Claude's latest answer from the chat card and
/// types it into whatever text field is active, in any app.
final class KeyboardViewController: UIInputViewController {
    private let ink = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
    private let cream = UIColor(red: 0.98, green: 0.976, blue: 0.96, alpha: 1)
    private let orange = UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    private let height: CGFloat = 200
    private let character = CharacterView(frame: .zero)
    private let preview = UITextView()
    private let insert = UIButton(type: .custom)
    private let globe = UIButton(type: .custom)
    private let space = UIButton(type: .custom)
    private let delete = UIButton(type: .custom)
    private let enter = UIButton(type: .custom)

    private var answer: String?
    private var shownWritten: Date?
    private var repeatTimer: Timer?
    private var refreshTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = cream
        inputView?.allowsSelfSizing = true
        let spine = UIView()
        spine.isUserInteractionEnabled = false
        spine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spine)
        let tall = spine.heightAnchor.constraint(equalToConstant: height)
        tall.priority = .init(999)
        NSLayoutConstraint.activate([
            spine.topAnchor.constraint(equalTo: view.topAnchor),
            spine.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            spine.widthAnchor.constraint(equalToConstant: 1),
            tall,
        ])

        character.showsTile = false
        character.isSteady = true
        view.addSubview(character)

        preview.isEditable = false
        preview.isSelectable = false
        preview.backgroundColor = .clear
        preview.font = .systemFont(ofSize: 15)
        preview.textColor = ink
        preview.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        preview.textContainer.lineFragmentPadding = 0
        preview.showsVerticalScrollIndicator = true
        view.addSubview(preview)

        style(insert, title: "Insert", fill: orange, text: .white, weight: .semibold)
        insert.addTarget(self, action: #selector(insertAnswer), for: .touchUpInside)

        style(globe, symbol: "globe")
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        style(space, title: "space", fill: .white, text: ink, weight: .regular)
        space.addTarget(self, action: #selector(typeSpace), for: .touchUpInside)

        style(delete, symbol: "delete.left")
        delete.addTarget(self, action: #selector(startDeleting), for: .touchDown)
        delete.addTarget(self, action: #selector(stopDeleting), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        style(enter, symbol: "return")
        enter.addTarget(self, action: #selector(typeReturn), for: .touchUpInside)

        for key in [insert, globe, space, delete, enter] { view.addSubview(key) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        show(Draft.latest())
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.showIfNewer()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDeleting()
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// Shows an answer written while the keyboard is up, such as one from
    /// the chat card when it opens over the keyboard.
    private func showIfNewer() {
        let lookup = Draft.latest()
        if case .found(_, let written) = lookup, written != shownWritten { show(lookup) }
    }

    /// Shows Claude's latest answer, or explains why there is none to show.
    private func show(_ lookup: Draft.Lookup) {
        switch lookup {
        case .found(let text, let written):
            answer = text
            shownWritten = written
            preview.text = text
            preview.textColor = ink
            NSLog("PhoneUseKeyboard answer of %d characters written %.0f s ago", text.count, -written.timeIntervalSinceNow)
        case .empty, .unreadable:
            answer = nil
            shownWritten = nil
            preview.textColor = ink.withAlphaComponent(0.55)
            preview.text = needsFullAccess
                ? "Claude Phone needs Full Access to see Claude's answers. Turn it on in Settings, General, Keyboard, Keyboards, Claude Phone, Allow Full Access."
                : "Ask Claude something first, then come back here."
            if case .unreadable(let status) = lookup {
                NSLog("PhoneUseKeyboard could not read the answer, status %d, full access %@", status, hasFullAccess ? "on" : "off")
            } else {
                NSLog("PhoneUseKeyboard no answer yet, full access %@", hasFullAccess ? "on" : "off")
            }
        }
        insert.isEnabled = answer != nil
        insert.alpha = answer == nil ? 0.45 : 1
        preview.setContentOffset(.zero, animated: false)
    }

    /// Whether the keyboard asks for Full Access and doesn't have it.
    private var needsFullAccess: Bool {
        let attributes = (Bundle.main.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])?["NSExtensionAttributes"]
        let requests = (attributes as? [String: Any])?["RequestsOpenAccess"] as? Bool ?? false
        return requests && !hasFullAccess
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        let side: CGFloat = 10
        let gap: CGFloat = 6
        let keyHeight: CGFloat = 46
        let keysTop = view.bounds.height - keyHeight - 10

        character.frame = CGRect(x: side, y: 12, width: 44, height: 44)
        preview.frame = CGRect(x: side + 54, y: 10, width: width - side * 2 - 54, height: keysTop - 20)

        globe.isHidden = !needsInputModeSwitchKey
        var x = side
        if !globe.isHidden {
            globe.frame = CGRect(x: x, y: keysTop, width: 46, height: keyHeight)
            x += 46 + gap
        }
        let insertWidth: CGFloat = 96
        let deleteWidth: CGFloat = 56
        let enterWidth: CGFloat = 56
        let spaceWidth = width - side - x - gap * 3 - insertWidth - deleteWidth - enterWidth
        space.frame = CGRect(x: x, y: keysTop, width: max(60, spaceWidth), height: keyHeight)
        x = space.frame.maxX + gap
        delete.frame = CGRect(x: x, y: keysTop, width: deleteWidth, height: keyHeight)
        x += deleteWidth + gap
        enter.frame = CGRect(x: x, y: keysTop, width: enterWidth, height: keyHeight)
        x += enterWidth + gap
        insert.frame = CGRect(x: x, y: keysTop, width: insertWidth, height: keyHeight)
    }

    @objc private func insertAnswer() {
        guard let answer else { return }
        textDocumentProxy.insertText(answer)
    }

    @objc private func typeSpace() {
        textDocumentProxy.insertText(" ")
    }

    @objc private func typeReturn() {
        textDocumentProxy.insertText("\n")
    }

    /// Deletes one character, then keeps deleting while the key is held.
    @objc private func startDeleting() {
        textDocumentProxy.deleteBackward()
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
            }
        }
    }

    @objc private func stopDeleting() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func style(_ key: UIButton, title: String, fill: UIColor, text: UIColor, weight: UIFont.Weight) {
        key.backgroundColor = fill
        key.layer.cornerRadius = 10
        key.layer.cornerCurve = .continuous
        key.setAttributedTitle(
            NSAttributedString(string: title, attributes: [.font: UIFont.systemFont(ofSize: 16, weight: weight), .foregroundColor: text]),
            for: .normal)
    }

    private func style(_ key: UIButton, symbol: String) {
        key.backgroundColor = .white
        key.layer.cornerRadius = 10
        key.layer.cornerCurve = .continuous
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        key.setImage(image, for: .normal)
        key.tintColor = ink
    }
}
