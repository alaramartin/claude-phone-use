import ReplayKit
import SwiftUI
import UIKit

/// Follows the character's position on the display as reported by the screen
/// broadcast, and works out where it was let go.
final class ScreenTracker: ObservableObject {
    static let shared = ScreenTracker()

    @Published private(set) var isBroadcasting = false
    @Published private(set) var center: CGPoint?
    @Published private(set) var drop: CGPoint?

    private var receivers: [ScreenLink.Receiver] = []
    private(set) var pixelsPerPoint: CGFloat = UIScreen.main.scale
    private var path: [(time: TimeInterval, center: CGPoint)] = []
    private var restTimer: Timer?
    private var inlet: Wire.Inlet?

    func start() {
        guard receivers.isEmpty else { return }
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.screenChannel) { [weak self] value in
            self?.screenChanged(value)
        })
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.characterChannel) { [weak self] value in
            self?.characterMoved(ScreenLink.Sighting(packed: value))
        })
        let inlet = Wire.Inlet { [weak self] kind, first, second, bytes in
            DispatchQueue.main.async { self?.received(kind: kind, first, second, bytes) }
        }
        do {
            try inlet.start()
            self.inlet = inlet
        } catch {
            Lab.log("wire failed to start: \(error)")
        }
    }

    private func received(kind: UInt32, _ first: UInt32, _ second: UInt32, _ bytes: Data) {
        switch kind {
        case Wire.patch:
            let width = Int(first >> 16), height = Int(first & 0xFFFF)
            FloatingCharacter.shared.showUnder(Pictures.image(width: width, height: height, rgb: bytes))
        case Wire.plate:
            MainActor.assumeIsolated { Stage.shared.receivePlate(width: Int(first), height: Int(second), pixels: bytes) }
        case Wire.frontApp:
            if let identifier = String(data: bytes, encoding: .utf8) {
                MainActor.assumeIsolated { Stage.shared.noteFrontApp(identifier) }
            }
        default:
            break
        }
    }

    private func screenChanged(_ value: UInt64) {
        guard value != 0 else {
            isBroadcasting = false
            FloatingCharacter.shared.showUnder(nil)
            Lab.log("broadcast ended")
            return
        }
        let width = CGFloat(value >> 16 & 0xFFFF)
        let height = CGFloat(value & 0xFFFF)
        let format = UInt32(value >> 32)
        let code = String(bytes: [24, 16, 8, 0].map { UInt8(format >> $0 & 0xFF) }, encoding: .ascii) ?? "?"
        let bounds = UIScreen.main.bounds
        pixelsPerPoint = width / min(bounds.width, bounds.height)
        let started = !isBroadcasting
        isBroadcasting = true
        FloatingCharacter.shared.publishShape()
        if started { FloatingCharacter.shared.blink() }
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

        restTimer?.invalidate()
        restTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.cameToRest()
        }
    }

    /// The window springs to a corner once the finger lifts. Walking back from
    /// the resting point, the spring is the last fast stretch, and the finger
    /// let go at the slowest moment just before it.
    private func cameToRest() {
        guard let rest = path.last else { return }
        defer {
            path.removeAll()
            path.append((CACurrentMediaTime(), rest.center))
        }
        let travelled = path.map { hypot($0.center.x - rest.center.x, $0.center.y - rest.center.y) }.max() ?? 0
        guard travelled > 12 else { return }

        let speeds = path.indices.map { index -> CGFloat in
            var earlier = index
            while earlier > 0, path[index].time - path[earlier].time < 0.05 { earlier -= 1 }
            let elapsed = path[index].time - path[earlier].time
            guard elapsed > 0 else { return 0 }
            return hypot(path[index].center.x - path[earlier].center.x, path[index].center.y - path[earlier].center.y) / CGFloat(elapsed)
        }

        var index = path.count - 1
        while index > 0, speeds[index] < 300 { index -= 1 }
        guard index > 0 else {
            Lab.log(String(format: "HOLD (%.1f, %.1f)", Double(rest.center.x), Double(rest.center.y)))
            return
        }
        var slowest = index
        var springPeak = speeds[index]
        while index > 0 {
            if speeds[index] < speeds[slowest] { slowest = index }
            springPeak = max(springPeak, speeds[index])
            if speeds[index] > 1.5 * speeds[slowest] + 100, speeds[slowest] < 0.6 * springPeak { break }
            index -= 1
        }
        let release = path[slowest].center
        let start = path[0].center
        guard hypot(release.x - start.x, release.y - start.y) > 30 else {
            Lab.log(String(format: "SETTLED (%.1f, %.1f)", Double(rest.center.x), Double(rest.center.y)))
            return
        }
        let kind = speeds[slowest] > 250 ? "FLICK" : "DROP"
        drop = kind == "DROP" ? release : nil
        if kind == "DROP" {
            Task { @MainActor in Stage.shared.summon(forDropAt: release) }
        }
        Lab.log(String(
            format: "%@ (%.1f, %.1f) at %.0f pt/s, landed (%.1f, %.1f), %d samples", kind,
            Double(release.x), Double(release.y), Double(speeds[slowest]),
            Double(rest.center.x), Double(rest.center.y), path.count))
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
