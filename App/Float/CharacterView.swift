import UIKit

/// Draws the animated character with Core Animation, for use inside any
/// window the app owns, including the floating window.
final class CharacterView: UIView {
    private let side = 240
    private var timer: Timer?
    private let startTime = CACurrentMediaTime()

    /// Whether the character sits on its cream tile or on nothing.
    var showsTile = true {
        didSet {
            backgroundColor = showsTile ? UIColor(cgColor: Mascot.tileColor) : .clear
            isOpaque = showsTile
            draw()
        }
    }

    /// A steady character keeps its body still and only blinks, walks its
    /// legs and waves, so its outline on the display doesn't move.
    var isSteady = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.magnificationFilter = .nearest
        layer.contentsGravity = .resizeAspect
        backgroundColor = UIColor(cgColor: Mascot.tileColor)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        draw()
        let timer = Timer(timeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in self?.draw() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func draw() {
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        Mascot.draw(in: context, side: side, time: CACurrentMediaTime() - startTime, tile: showsTile, steady: isSteady)
        layer.contents = context.makeImage()
    }
}
