import UIKit

/// Everything the app draws inside the floating window: the character, and a
/// reply bubble beside it when there is something to say.
final class FloatingContentView: UIView {
    let character = CharacterView(frame: .zero)
    private let bubble = UILabel()

    var message: String? {
        didSet {
            bubble.text = message
            bubble.isHidden = message == nil
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(cgColor: Mascot.tileColor)
        bubble.numberOfLines = 0
        bubble.font = .systemFont(ofSize: 13, weight: .medium)
        bubble.textColor = UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)
        bubble.adjustsFontSizeToFitWidth = true
        bubble.minimumScaleFactor = 0.6
        bubble.isHidden = true
        addSubview(bubble)
        addSubview(character)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard message != nil else {
            character.frame = bounds
            return
        }
        let square = bounds.height
        character.frame = CGRect(x: bounds.width - square, y: 0, width: square, height: square)
        bubble.frame = CGRect(x: 12, y: 8, width: max(0, bounds.width - square - 16), height: bounds.height - 16)
    }
}
