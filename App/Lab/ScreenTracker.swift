import ReplayKit
import SwiftUI
import UIKit

/// Follows the character's position on the display as reported by the screen
/// broadcast, and works out where it was let go.
final class ScreenTracker: ObservableObject {
    static let shared = ScreenTracker()

    @Published private(set) var isBroadcasting = false
    @Published private(set) var center: CGPoint?

    private var receivers: [ScreenLink.Receiver] = []
    private var pixelsPerPoint: CGFloat = UIScreen.main.scale
    private var path: [(time: TimeInterval, center: CGPoint)] = []
    private var restTimer: Timer?
    private var lastRest: CGPoint?

    func start() {
        guard receivers.isEmpty else { return }
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.screenChannel) { [weak self] value in
            self?.screenChanged(value)
        })
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.characterChannel) { [weak self] value in
            self?.characterMoved(ScreenLink.Sighting(packed: value))
        })
    }

    private func screenChanged(_ value: UInt64) {
        guard value != 0 else {
            isBroadcasting = false
            Lab.log("broadcast ended")
            return
        }
        let width = CGFloat(value >> 16 & 0xFFFF)
        let height = CGFloat(value & 0xFFFF)
        let format = UInt32(value >> 32)
        let code = String(bytes: [24, 16, 8, 0].map { UInt8(format >> $0 & 0xFF) }, encoding: .ascii) ?? "?"
        let bounds = UIScreen.main.bounds
        pixelsPerPoint = width / min(bounds.width, bounds.height)
        isBroadcasting = true
        Lab.log("broadcast frames \(Int(width))x\(Int(height)) format=\(code) pixelsPerPoint=\(pixelsPerPoint)")
    }

    private func characterMoved(_ sighting: ScreenLink.Sighting) {
        guard !sighting.isEmpty else {
            center = nil
            Lab.log("track lost")
            return
        }
        let point = CGPoint(
            x: (CGFloat(sighting.x) + CGFloat(sighting.width) / 2) / pixelsPerPoint,
            y: (CGFloat(sighting.y) + CGFloat(sighting.height) / 2) / pixelsPerPoint)
        center = point
        let now = CACurrentMediaTime()
        path.append((now, point))
        if path.count > 600 { path.removeFirst(path.count - 600) }
        Lab.log(String(
            format: "track (%.1f, %.1f) size %.0fx%.0f", Double(point.x), Double(point.y),
            Double(CGFloat(sighting.width) / pixelsPerPoint), Double(CGFloat(sighting.height) / pixelsPerPoint)))

        restTimer?.invalidate()
        restTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.cameToRest()
        }
    }

    /// The window springs to a corner once the finger lifts. Walking back from
    /// the resting point, the spring is the stretch where every frame is
    /// closer to the resting point than the one before; it starts where the
    /// finger let go.
    private func cameToRest() {
        guard let rest = path.last?.center else { return }
        if let lastRest, hypot(lastRest.x - rest.x, lastRest.y - rest.y) < 3 {
            path.removeAll()
            path.append((CACurrentMediaTime(), rest))
            return
        }
        var index = path.count - 1
        while index > 0 {
            let later = hypot(path[index].center.x - rest.x, path[index].center.y - rest.y)
            let earlier = hypot(path[index - 1].center.x - rest.x, path[index - 1].center.y - rest.y)
            if earlier + 0.5 < later { break }
            index -= 1
        }
        let release = path[index].center
        Lab.log(String(
            format: "REST (%.1f, %.1f) after %d samples, DROP (%.1f, %.1f)", Double(rest.x), Double(rest.y),
            path.count, Double(release.x), Double(release.y)))
        lastRest = rest
        path.removeAll()
        path.append((CACurrentMediaTime(), rest))
    }
}

/// Holds the system's control for starting and stopping the screen
/// broadcast, and presses it on request.
final class BroadcastControl {
    static let shared = BroadcastControl()

    let picker: RPSystemBroadcastPickerView = {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = "dev.alara.phoneuse.broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }()

    private var button: UIButton? {
        picker.subviews.compactMap { $0 as? UIButton }.first
    }

    func tint(_ color: UIColor) {
        picker.tintColor = color
        guard let button else { return }
        button.tintColor = color
        if let image = button.image(for: .normal) ?? button.imageView?.image {
            button.setImage(image.withRenderingMode(.alwaysTemplate), for: .normal)
        }
    }

    func press() {
        guard let button else {
            Lab.log("broadcast control has no button; subviews=\(picker.subviews.map { NSStringFromClass(type(of: $0)) })")
            return
        }
        Lab.log("broadcast control pressed")
        button.sendActions(for: .touchDown)
        button.sendActions(for: .touchUpInside)
    }
}

/// Shows the system's broadcast control.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        BroadcastControl.shared.tint(UIColor(cgColor: Mascot.bodyColor))
        return BroadcastControl.shared.picker
    }

    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
}
