import UIKit

/// The pill: the floating window widened beside the character. It opens when
/// the character is dropped, with a text field that asks for the keyboard and
/// a microphone listening at the same time. Spoken words appear in the field.
/// The reply replaces it, and the pill folds back into the character.
@MainActor
final class WindowPill {
    static let shared = WindowPill()

    enum Phase: Equatable {
        case closed
        case listening
        case replying
    }

    private(set) var phase = Phase.closed
    /// Where on the display the question is about, in points.
    private(set) var point: CGPoint?
    private var closeTimer: Timer?

    /// Opens the pill, or closes it if it is already open.
    func toggle(at point: CGPoint?, reason: String) {
        if phase == .closed {
            open(at: point, reason: reason)
        } else {
            Lab.log("pill: closed by \(reason)")
            close()
        }
    }

    func open(at point: CGPoint?, reason: String) {
        guard phase == .closed, FloatingCharacter.shared.isActive else { return }
        self.point = point
        phase = .listening
        let place = point.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "unknown"
        Lab.log("pill: opened by \(reason) at \(place)")
        FloatingCharacter.shared.onPillInput(
            typing: { [weak self] in
                // Typing takes over from the microphone.
                guard let self, self.phase == .listening else { return }
                Lab.log("pill: typing")
                Listener.shared.stop(deliver: false)
            },
            submit: { [weak self] text in
                Listener.shared.stop(deliver: false)
                self?.answer(text)
            })
        FloatingCharacter.shared.showPill(.listening(""))
        Listener.shared.start(
            words: { [weak self] words in
                guard let self, self.phase == .listening else { return }
                FloatingCharacter.shared.showPill(.listening(words))
            },
            done: { [weak self] question in
                self?.answer(question)
            })
    }

    private func answer(_ question: String) {
        guard phase == .listening else { return }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            Lab.log("pill: heard nothing")
            close()
            return
        }
        let reply = ScriptedReplies.reply(to: trimmed)
        Lab.log("pill: asked \u{201C}\(trimmed)\u{201D}, reply: \(reply)")
        phase = .replying
        FloatingCharacter.shared.showPill(.reply(reply))
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    func close() {
        guard phase != .closed else { return }
        closeTimer?.invalidate()
        phase = .closed
        Listener.shared.stop(deliver: false)
        FloatingCharacter.shared.showPill(nil)
    }
}
