import UIKit

/// Everything the app draws inside the floating window: the character on its
/// tile, and beside it the pill's text when the window is widened.
final class FloatingContentView: UIView {
    enum PillText: Equatable {
        /// Words heard so far. Empty while waiting for the first one.
        case listening(String)
        case reply(String)
    }

    let character = CharacterView(frame: .zero)
    private let label = UILabel()
    private let dots = UILabel()
    let field = UITextField()

    /// Called with the text when return is pressed in the field.
    var onSubmit: ((String) -> Void)?

    var pill: PillText? {
        didSet { render() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(cgColor: Mascot.tileColor)

        label.numberOfLines = 0
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.55
        label.isHidden = true
        addSubview(label)

        dots.font = .systemFont(ofSize: 11, weight: .semibold)
        dots.textColor = UIColor(cgColor: Mascot.bodyColor)
        dots.isHidden = true
        addSubview(dots)

        field.font = .systemFont(ofSize: 15, weight: .medium)
        field.textColor = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
        field.tintColor = UIColor(cgColor: Mascot.bodyColor)
        field.placeholder = "Ask about this"
        field.returnKeyType = .send
        field.autocorrectionType = .no
        field.isHidden = true
        field.delegate = self
        field.addTarget(self, action: #selector(fieldChanged), for: .editingChanged)
        addSubview(field)

        character.showsTile = false
        character.isSteady = true
        addSubview(character)
    }

    /// Whether the field's text came from the keyboard, in which case
    /// spoken words no longer replace it.
    private var typedByHand = false

    /// Called the first time a key is typed into the field.
    var onTyping: (() -> Void)?

    @objc private func fieldChanged() {
        Lab.log("field text: \u{201C}\(field.text ?? "")\u{201D}")
        if !typedByHand {
            typedByHand = true
            dots.text = "TYPE YOUR QUESTION"
            onTyping?()
        }
    }

    /// Shows the text field and asks for the keyboard.
    func beginTyping() {
        field.text = ""
        typedByHand = false
        field.isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        window?.makeKey()
        if let scene = window?.windowScene {
            PURequestKeyboardFocus(scene) { answer in
                Lab.log("typing: keyboard focus \(answer)")
            }
        }
        let focused = field.becomeFirstResponder()
        Lab.log("typing: first responder=\(focused) key window=\(window?.isKeyWindow ?? false) can=\(field.canBecomeFirstResponder)")
    }

    func endTyping() {
        guard !field.isHidden else { return }
        field.resignFirstResponder()
        if let scene = window?.windowScene { PURemoveKeyboardFocus(scene) }
        field.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func render() {
        let ink = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
        switch pill {
        case nil:
            label.isHidden = true
            dots.isHidden = true
            endTyping()
        case .listening(let words):
            label.isHidden = true
            dots.isHidden = false
            dots.text = "LISTENING, OR TYPE"
            if field.isHidden { beginTyping() }
            if !typedByHand { field.text = words }
        case .reply(let text):
            endTyping()
            label.isHidden = false
            dots.isHidden = true
            label.font = .systemFont(ofSize: 14, weight: .medium)
            label.text = text
            label.textColor = ink
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let square = bounds.height
        let spriteSide = square * 0.8
        character.frame = CGRect(
            x: bounds.width - square / 2 - spriteSide / 2, y: square / 2 - spriteSide / 2,
            width: spriteSide, height: spriteSide)
        let textWidth = max(0, bounds.width - square - 8)
        let showsDots = !dots.isHidden
        dots.frame = CGRect(x: 16, y: 10, width: textWidth, height: 14)
        let top: CGFloat = showsDots ? 26 : 10
        label.frame = CGRect(x: 16, y: top, width: textWidth, height: bounds.height - top - 10)
        field.frame = CGRect(x: 16, y: top, width: textWidth, height: bounds.height - top - 10)
    }
}

extension FloatingContentView: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        Lab.log("field return: \u{201C}\(textField.text ?? "")\u{201D}")
        onSubmit?(textField.text ?? "")
        return false
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        Lab.log("field began editing")
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        Lab.log("field ended editing")
    }
}
