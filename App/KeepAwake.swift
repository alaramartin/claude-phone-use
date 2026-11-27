import AVFoundation
import Foundation
import UIKit

/// Keeps the app's process running while another app is in front, so the tunnel and its
/// connections stay open.
///
/// The app declares the `audio` background mode and plays a looping silent sound in a
/// `.playback` session mixed with other audio. iOS keeps a process running for as long as it
/// is playing, and mixing leaves music and other sound from other apps alone. Each test also
/// holds a background task while it runs, which covers the first seconds after the app leaves
/// the foreground should the audio session fail to start.
///
/// It watches for the times iOS stops it: a gap in a one-second heartbeat means the process
/// was suspended, and audio interruptions, media services resets and background task expiry
/// are logged as they happen.
@MainActor
final class KeepAwake {
    static let shared = KeepAwake()

    private(set) var isOn = false
    var log: (String) -> Void = { Lab.log("link keep-awake: \($0)") }

    private var player: AVAudioPlayer?
    private var heartbeat: Task<Void, Never>?
    private var lastBeat = Date()
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let watch: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "app entered the background"),
            (UIApplication.willEnterForegroundNotification, "app is coming to the foreground"),
            (UIApplication.didBecomeActiveNotification, "app is active"),
            (UIApplication.willResignActiveNotification, "app is resigning active"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory warning"),
            (UIApplication.willTerminateNotification, "app will terminate"),
        ]
        for (name, text) in watch {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let remaining = UIApplication.shared.backgroundTimeRemaining
                    let budget = remaining > 1e6 ? "unlimited" : String(format: "%.0f s", remaining)
                    KeepAwake.shared.log("\(text), background time \(budget), audio \(KeepAwake.shared.player?.isPlaying == true ? "playing" : "off")")
                }
            })
        }
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
            MainActor.assumeIsolated { KeepAwake.shared.interrupted(type: type, reason: reason) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                KeepAwake.shared.log("media services were reset")
                if KeepAwake.shared.isOn { KeepAwake.shared.startAudio() }
            }
        })
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            startAudio()
            startHeartbeat()
        } else {
            player?.stop()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            heartbeat?.cancel()
            heartbeat = nil
            log("off")
        }
    }

    /// Runs `body` inside a background task named `name`, logging if iOS expires it first.
    func whileRunning<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated {
                KeepAwake.shared.log("iOS expired the background task \(name)")
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
        if id == .invalid { log("iOS gave no background task for \(name)") }
        defer {
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        }
        return try await body()
    }

    private func startAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence(seconds: 2))
            player.numberOfLoops = -1
            player.volume = 0.01
            guard player.play() else {
                log("the silent player would not start")
                return
            }
            self.player = player
            log("on: silent audio playing in a mixed playback session")
        } catch {
            log("audio session failed: \(error)")
        }
    }

    private func interrupted(type: AVAudioSession.InterruptionType?, reason: AVAudioSession.InterruptionReason?) {
        switch type {
        case .began:
            log("audio interrupted (reason \(reason.map { "\($0.rawValue)" } ?? "none"))")
        case .ended:
            log("audio interruption ended, restarting")
            if isOn { startAudio() }
        default:
            log("audio interruption of unknown type")
        }
    }

    private func startHeartbeat() {
        lastBeat = Date()
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                let now = Date()
                let gap = now.timeIntervalSince(self.lastBeat)
                if gap > 3 {
                    self.log(String(format: "the process was suspended for about %.0f s", gap - 1))
                }
                self.lastBeat = now
            }
        }
    }

    /// A mono 16-bit WAV of silence.
    static func silence(seconds: Double, rate: Int = 8000) -> Data {
        let samples = Int(Double(rate) * seconds)
        var data = Data()
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        append32(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(rate))
        append32(UInt32(rate * 2))
        append16(2)
        append16(16)
        data.append(contentsOf: Array("data".utf8))
        append32(UInt32(samples * 2))
        data.append(Data(count: samples * 2))
        return data
    }
}
