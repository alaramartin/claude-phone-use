import CoreGraphics
import Foundation

/// Draws the character as pixel art on a square tile.
///
/// The character sits on a 14 x 9 cell grid: a 10-cell-wide body, two-cell arms
/// on either side, one-cell eyes and four legs.
enum Mascot {
    static let bodyColor = CGColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)
    static let eyeColor = CGColor(srgbRed: 0.10, green: 0.09, blue: 0.08, alpha: 1)
    static let tileColor = CGColor(srgbRed: 0.98, green: 0.976, blue: 0.96, alpha: 1)

    private static let cycle = 9.0

    static func draw(in ctx: CGContext, side: Int, time: Double, tile: Bool = true, steady: Bool = false) {
        let s = CGFloat(side)
        if tile {
            ctx.setFillColor(tileColor)
            ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        } else {
            ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
        }

        let cell = floor(s / 20)
        let quarter = cell / 4
        let phase = time.truncatingRemainder(dividingBy: cycle)
        let beat = Int(floor(time / 0.2))

        var top = (s - cell * 9) / 2
        let left = (s - cell * 14) / 2

        if !steady, sin(time * 2 * .pi / 1.6) < 0 { top += quarter }
        if !steady, (7.6..<8.1).contains(phase) {
            let lift = sin(.pi * (phase - 7.6) / 0.5) * 1.5 * Double(cell)
            top -= (CGFloat(lift) / quarter).rounded() * quarter
        }

        let blinking = time.truncatingRemainder(dividingBy: 3.7) < 0.15
        let walking = (3.0..<4.6).contains(phase)
        let waving = (5.5..<6.9).contains(phase)

        ctx.saveGState()
        ctx.translateBy(x: 0, y: s)
        ctx.scaleBy(x: 1, y: -1)

        func fill(_ col: CGFloat, _ row: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: left + col * cell, y: top + row * cell, width: w * cell, height: h * cell))
        }

        fill(2, 0, 10, 7, bodyColor)
        fill(0, 3, 2, 2, bodyColor)

        let armLift: CGFloat = waving ? (beat % 2 == 0 ? 2 : 1) : 0
        fill(12, 3 - armLift, 2, 2, bodyColor)

        for (index, col) in [2, 4, 9, 11].enumerated() {
            let lifted = walking && (index % 2 == beat % 2)
            fill(CGFloat(col), 7, 1, lifted ? 1 : 2, bodyColor)
        }

        for col in [4, 9] {
            if blinking {
                fill(CGFloat(col), 2.4, 1, 0.25, eyeColor)
            } else {
                fill(CGFloat(col), 2, 1, 1, eyeColor)
            }
        }

        ctx.restoreGState()
    }
}
