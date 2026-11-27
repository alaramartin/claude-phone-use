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
    private var pixelsPerPoint: CGFloat = UIScreen.main.scale
    private var path: [(time: TimeInterval, center: CGPoint)] = []
    private var restTimer: Timer?
    private let capture = ScreenLink.Sender(channel: ScreenLink.captureChannel)
    private var drops = 0
    private var inbox: FrameInbox?

    func start() {
        guard receivers.isEmpty else { return }
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.screenChannel) { [weak self] value in
            self?.screenChanged(value)
        })
        receivers.append(ScreenLink.Receiver(channel: ScreenLink.characterChannel) { [weak self] value in
            self?.characterMoved(ScreenLink.Sighting(packed: value))
        })
        let inbox = FrameInbox { [weak self] kind, width, height, pixels in
            DispatchQueue.main.async { self?.frameArrived(kind: kind, width: width, height: height, pixels: pixels) }
        }
        do {
            try inbox.start()
            self.inbox = inbox
        } catch {
            Lab.log("frame inbox failed to start: \(error)")
        }
    }

    /// Saves a frame the extension sent for the latest drop as a PPM image
    /// in the app's documents.
    private func frameArrived(kind: UInt32, width: Int, height: Int, pixels: Data) {
        let files = FileManager.default
        let folder = files.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("drops")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(drops)-\(kind == FramePost.release ? "release" : "under").ppm"
        var data = Data("P6\n\(width) \(height)\n255\n".utf8)
        data.append(pixels)
        do {
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            Lab.log("drop frame saved drops/\(name) \(width)x\(height)")
        } catch {
            Lab.log("drop frame not saved: \(error.localizedDescription)")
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
            drops += 1
            Lab.log("drop \(drops) requested frames")
            capture.send(ScreenLink.CaptureRequest(
                milliseconds: UInt64(path[slowest].time * 1000),
                x: Int(release.x * pixelsPerPoint), y: Int(release.y * pixelsPerPoint)).packed)
        }
        if kind == "DROP", UIApplication.shared.applicationState != .active {
            AskPrompt.shared.ask(about: release)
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
