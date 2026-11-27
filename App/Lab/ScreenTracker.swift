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
    private let plateRequest = ScreenLink.Sender(channel: ScreenLink.plateChannel)
    private var wasDimmed = false
    private var lastCenter: CGPoint?
    private var bodyWidth: CGFloat = 60
    private var held: (point: CGPoint, time: TimeInterval)?
    private var quietUntil: TimeInterval = 0

    /// Movement during the next seconds is the window changing shape, and is
    /// not read as a drop.
    func expectReshape() {
        quietUntil = CACurrentMediaTime() + 1.5
        path.removeAll()
    }
    private var brightSince: TimeInterval = 0
    /// The display without the floating window, as of the last request.
    private(set) var lastPlate: UIImage?

    /// Asks the screen feed for a picture of the display without the window.
    func requestPlate() {
        plateRequest.send(UInt64(Date().timeIntervalSince1970 * 1000))
    }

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
        if kind == Wire.plate {
            lastPlate = Pictures.image(width: Int(first), height: Int(second), rgb: bytes)
            Lab.log("picture of the screen arrived \(first)x\(second)")
        }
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
        let started = !isBroadcasting
        isBroadcasting = true
        FloatingCharacter.shared.publishShape()
        _ = started
        Lab.log("broadcast frames \(Int(width))x\(Int(height)) format=\(code) pixelsPerPoint=\(pixelsPerPoint)")
    }

    private func characterMoved(_ sighting: ScreenLink.Sighting) {
        guard !sighting.isEmpty else {
            center = nil
            Lab.log("track lost")
            return
        }
        let now = CACurrentMediaTime()
        if sighting.dimmed {
            // With the system's buttons enabled, it dims the window when it
            // is tapped. It also dims it for the first seconds after it
            // starts, so a tap is a dimming that follows a stretch of normal.
            // With the buttons off, dimming comes from other things, such as
            // the chat opening, and means nothing.
            let settled = now - FloatingCharacter.shared.startedAt > 4
            let buttonsOn = FloatingCharacter.shared.controlsStyle != 2
            if buttonsOn, !wasDimmed, settled, now - brightSince > 0.8, now > quietUntil { tapped() }
            wasDimmed = true
        } else {
            if wasDimmed { brightSince = now }
            wasDimmed = false
        }
        let point = CGPoint(
            x: (CGFloat(sighting.x) + CGFloat(sighting.width) / 2) / pixelsPerPoint,
            y: (CGFloat(sighting.y) + CGFloat(sighting.height) / 2) / pixelsPerPoint)
        center = point
        lastCenter = point
        bodyWidth = CGFloat(sighting.width) / pixelsPerPoint
        if let previous = path.last {
            // The window can't move this fast under a finger. A jump means
            // the finder picked up something else, or the window reshaped.
            let elapsed = max(now - previous.time, 0.001)
            if hypot(point.x - previous.center.x, point.y - previous.center.y) / CGFloat(elapsed) > 6000 {
                path.removeAll()
            }
        }
        path.append((now, point))
        if path.count > 600 { path.removeFirst(path.count - 600) }

        // After a hold, the window leaving fast is the system springing it to
        // an edge, which means the finger has lifted. The drop is known then,
        // without waiting for the window to arrive.
        if let held, now > quietUntil, now - held.time < 20, path.count >= 3 {
            let earlier = path[path.count - 3]
            let elapsed = max(now - earlier.time, 0.001)
            let speed = hypot(point.x - earlier.center.x, point.y - earlier.center.y) / CGFloat(elapsed)
            if speed > 600, hypot(point.x - held.point.x, point.y - held.point.y) > 40 {
                self.held = nil
                quietUntil = now + 1.2
                dropped(at: held.point, landed: point, how: "after a hold, on the way to the edge")
            }
        }

        restTimer?.invalidate()
        restTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.cameToRest()
        }
    }

    /// The system dims the floating window when it is tapped. That is the
    /// tap: the dimming comes off again and the pill opens or closes.
    private func tapped() {
        Lab.log("TAP on the character")
        FloatingCharacter.shared.clearSystemControls()
        let at = center ?? lastCenter
        requestPlate()
        Task { @MainActor in WindowPill.shared.toggle(at: at, reason: "tap") }
    }

    /// The window springs to a corner once the finger lifts. Walking back from
    /// the resting point, the spring is the last fast stretch, and the finger
    /// let go at the slowest moment just before it.
    private func cameToRest() {
        guard let rest = path.last else { return }
        let now = CACurrentMediaTime()
        guard now > quietUntil else {
            path.removeAll()
            path.append((now, rest.center))
            return
        }
        defer {
            path.removeAll()
            path.append((CACurrentMediaTime(), rest.center))
        }
        let travelled = path.map { hypot($0.center.x - rest.center.x, $0.center.y - rest.center.y) }.max() ?? 0
        guard travelled > 12 else { return }

        // The system only ever parks the window against the left or right
        // edge. Still anywhere else means a finger is holding it there, as
        // long as it was seen being dragged there.
        guard isParked(rest.center) else {
            guard wasDragged(upTo: path.count - 1) else {
                Lab.log(String(format: "STRAY (%.1f, %.1f): it wasn't dragged there", Double(rest.center.x), Double(rest.center.y)))
                return
            }
            held = (rest.center, now)
            Lab.log(String(format: "HOLD (%.1f, %.1f)", Double(rest.center.x), Double(rest.center.y)))
            return
        }
        if let held, now - held.time < 20, hypot(held.point.x - rest.center.x, held.point.y - rest.center.y) > 25 {
            self.held = nil
            dropped(at: held.point, landed: rest.center, how: "after a hold")
            return
        }
        held = nil

        // No pause: the finger let go at the slowest moment before the final
        // spring to the edge.
        let speeds = path.indices.map { index -> CGFloat in
            var earlier = index
            while earlier > 0, path[index].time - path[earlier].time < 0.05 { earlier -= 1 }
            let elapsed = path[index].time - path[earlier].time
            guard elapsed > 0 else { return 0 }
            return hypot(path[index].center.x - path[earlier].center.x, path[index].center.y - path[earlier].center.y) / CGFloat(elapsed)
        }
        var index = path.count - 1
        while index > 0, speeds[index] < 300 { index -= 1 }
        guard index > 0 else { return }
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
        let moved = hypot(release.x - start.x, release.y - start.y) > 30
        let away = hypot(release.x - rest.center.x, release.y - rest.center.y) > 25
        guard moved, away, speeds[slowest] < 600, wasDragged(upTo: slowest) else {
            Lab.log(String(
                format: "SETTLED (%.1f, %.1f), slowest %.0f pt/s at (%.1f, %.1f)", Double(rest.center.x),
                Double(rest.center.y), Double(speeds[slowest]), Double(release.x), Double(release.y)))
            return
        }
        dropped(at: release, landed: rest.center, how: String(format: "at %.0f pt/s", Double(speeds[slowest])))
    }

    /// Whether the path up to an index looks like a finger dragging the
    /// window: many small steps over some time. The system moving the window
    /// by itself, or the finder landing on something else for a moment, gives
    /// a couple of big steps.
    private func wasDragged(upTo index: Int) -> Bool {
        guard index >= 6, index < path.count else { return false }
        guard path[index].time - path[0].time >= 0.2 else { return false }
        var length: CGFloat = 0
        for step in 1...index {
            let size = hypot(path[step].center.x - path[step - 1].center.x, path[step].center.y - path[step - 1].center.y)
            if size > 70 { return false }
            length += size
        }
        return length >= 30
    }

    /// Ignores movement for a while: the window is about to be moved or
    /// covered by something other than a finger.
    func quiet(for seconds: TimeInterval) {
        quietUntil = max(quietUntil, CACurrentMediaTime() + seconds)
        held = nil
        path.removeAll()
    }

    /// Ignores movement until told otherwise, or stops doing so.
    func setChatOpen(_ open: Bool) {
        quietUntil = CACurrentMediaTime() + (open ? 3600 : 2.5)
        held = nil
        path.removeAll()
    }

    private func dropped(at point: CGPoint, landed: CGPoint, how: String) {
        drop = point
        Lab.log(String(
            format: "DROP (%.1f, %.1f) %@, landed (%.1f, %.1f)", Double(point.x), Double(point.y), how,
            Double(landed.x), Double(landed.y)))
        requestPlate()
        quiet(for: 6)
        ChatNotice.shared.show()
    }

    /// Whether the window, centred on the character at this point, sits
    /// against the left or right edge of the display.
    private func isParked(_ center: CGPoint) -> Bool {
        let side = bodyWidth / ScreenLink.characterFraction
        let width = UIScreen.main.bounds.width
        return center.x - side / 2 < 48 || center.x + side / 2 > width - 48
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
