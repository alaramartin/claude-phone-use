import UIKit

/// Everything the app draws inside the floating window: the character, a
/// reply bubble beside it when there is something to say, and behind them the
/// part of the display the window covers, so the window looks like nothing is
/// there.
final class FloatingContentView: UIView {
    let character = CharacterView(frame: .zero)
    private let backdrop = UIImageView()
    private let bubble = UILabel()
    private let bubbleBack = UIView()

    var message: String? {
        didSet {
            bubble.text = message
            bubble.isHidden = message == nil
            bubbleBack.isHidden = message == nil
            setNeedsLayout()
        }
    }

    /// Picture of the display under the window. Nil shows the cream tile.
    var under: UIImage? {
        didSet {
            backdrop.image = under
            backdrop.isHidden = under == nil
            backgroundColor = under == nil ? UIColor(cgColor: Mascot.tileColor) : .black
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(cgColor: Mascot.tileColor)
        backdrop.contentMode = .scaleToFill
        backdrop.isHidden = true
        backdrop.layer.magnificationFilter = .linear
        addSubview(backdrop)

        bubbleBack.backgroundColor = UIColor(cgColor: Mascot.tileColor)
        bubbleBack.layer.cornerRadius = 14
        bubbleBack.layer.cornerCurve = .continuous
        bubbleBack.isHidden = true
        addSubview(bubbleBack)

        bubble.numberOfLines = 0
        bubble.font = .systemFont(ofSize: 13, weight: .medium)
        bubble.textColor = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
        bubble.adjustsFontSizeToFitWidth = true
        bubble.minimumScaleFactor = 0.6
        bubble.isHidden = true
        addSubview(bubble)

        character.showsTile = false
        character.isSteady = true
        addSubview(character)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        let square = bounds.height
        let spriteSide = square * 0.6
        character.frame = CGRect(
            x: bounds.width - square / 2 - spriteSide / 2, y: square / 2 - spriteSide / 2,
            width: spriteSide, height: spriteSide)
        bubbleBack.frame = CGRect(x: 6, y: 6, width: max(0, bounds.width - square - 4), height: bounds.height - 12)
        bubble.frame = bubbleBack.frame.insetBy(dx: 10, dy: 6)
    }
}
