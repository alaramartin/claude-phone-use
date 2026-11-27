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

        character.showsTile = false
        character.isSteady = true
        addSubview(character)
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
        case .listening(let words):
            label.isHidden = false
            dots.isHidden = false
            dots.text = "LISTENING"
            label.font = .systemFont(ofSize: 15, weight: .medium)
            label.text = words.isEmpty ? "Ask me about this" : words
            label.textColor = words.isEmpty ? ink.withAlphaComponent(0.4) : ink
        case .reply(let text):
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
    }
}
