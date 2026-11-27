import SwiftUI
import UIKit

/// The pill. When the character is tapped or dropped, the app comes to the
/// front showing a picture of the screen it was floating over, with the
/// character where it was and a text field beside it. Closing it returns to
/// the app that was in front and floats the character again.
@MainActor
final class Stage: ObservableObject {
    static let shared = Stage()

    @Published private(set) var isOpen = false
    @Published private(set) var backdrop: UIImage?
    @Published private(set) var anchor = CGPoint(x: 300, y: 600)
    @Published private(set) var reply: String?

    /// Bundle identifier of the app the character was floating over.
    private(set) var appBehind: String?
    private var pendingAnchor: CGPoint?
    private let plateRequest = ScreenLink.Sender(channel: ScreenLink.plateChannel)

    func noteFrontApp(_ identifier: String) {
        guard !identifier.hasPrefix(Bundle.main.bundleIdentifier ?? "dev.alara.phoneuse") else { return }
        if identifier != appBehind { Lab.log("app in front: \(identifier)") }
        appBehind = identifier
    }

    /// Brings the app forward for a drop at a point on the display.
    func summon(forDropAt point: CGPoint) {
        guard !isOpen, UIApplication.shared.applicationState != .active else { return }
        pendingAnchor = point
        Lab.log("pill: summoning for drop at (\(Int(point.x)), \(Int(point.y)))")
        FloatingCharacter.shared.summonApp()
    }

    /// Shows the pill. Called when the system hands the screen back to the app.
    func open() {
        guard !isOpen else { return }
        let screen = UIScreen.main.bounds
        anchor = pendingAnchor ?? ScreenTracker.shared.center ?? CGPoint(x: screen.width - 73, y: screen.height - 192)
        pendingAnchor = nil
        reply = nil
        backdrop = nil
        isOpen = true
        plateRequest.send(UInt64(Date().timeIntervalSince1970 * 1000))
        Lab.log("pill: open at (\(Int(anchor.x)), \(Int(anchor.y))) over \(appBehind ?? "unknown app")")
    }

    func receivePlate(width: Int, height: Int, pixels: Data) {
        guard isOpen, let image = Pictures.image(width: width, height: height, rgb: pixels) else { return }
        backdrop = image
        Lab.log("pill: picture of the screen arrived \(width)x\(height)")
    }

    func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let answer = ScriptedReplies.reply(to: trimmed)
        Lab.log("pill: asked \u{201C}\(trimmed)\u{201D} at (\(Int(anchor.x)), \(Int(anchor.y))), reply: \(answer)")
        reply = answer
    }

    /// Closes the pill, returns to the app behind and floats the character.
    func close() {
        guard isOpen else { return }
        Lab.log("pill: closing, returning to \(appBehind ?? "the home screen")")
        if let appBehind, !appBehind.contains("springboard") {
            AppSwitcher.open(appBehind)
        } else {
            AppSwitcher.goHome()
        }
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            if UIApplication.shared.applicationState != .active {
                if !FloatingCharacter.shared.isActive {
                    Lab.log("pill: floating the character again")
                    _ = await FloatingCharacter.shared.floatAndWait()
                }
                self.isOpen = false
                self.backdrop = nil
                self.reply = nil
            } else {
                Lab.log("pill: still in front after closing")
                self.isOpen = false
            }
        }
    }
}

/// Turns raw RGB bytes into images.
enum Pictures {
    static func image(width: Int, height: Int, rgb: Data) -> UIImage? {
        guard width > 0, height > 0, rgb.count >= width * height * 3,
            let provider = CGDataProvider(data: rgb as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
