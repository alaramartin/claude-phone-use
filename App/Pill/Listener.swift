import AVFoundation
import Speech

/// Listens to the microphone and turns speech into text, reporting the words
/// as they come and the final sentence once the speaker stops.
final class Listener {
    static let shared = Listener()

    private let engine = AVAudioEngine()
    private var recognizer = SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Timer?
    private var limit: Timer?
    private var heard = ""
    private var onWords: ((String) -> Void)?
    private var onDone: ((String) -> Void)?
    private var fake: Timer?

    /// Asks for the microphone and speech recognition, which iOS only grants
    /// while the app is on screen.
    func requestAccess() {
        AVAudioApplication.requestRecordPermission { granted in
            Lab.log("microphone allowed=\(granted)")
        }
        SFSpeechRecognizer.requestAuthorization { status in
            Lab.log("speech recognition status=\(status.rawValue)")
        }
    }

    var isListening: Bool { request != nil || fake != nil }

    /// Starts listening. `words` gets the sentence so far each time it grows,
    /// `done` gets the final sentence, empty when nothing was heard.
    func start(words: @escaping (String) -> Void, done: @escaping (String) -> Void) {
        stop(deliver: false)
        onWords = words
        onDone = done
        heard = ""

        if let scripted = UserDefaults.standard.string(forKey: "labFakeSpeech") {
            speak(scripted)
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            Lab.log("listener: speech recognition isn't available")
            finish()
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            Lab.log("listener: audio session error \(error.localizedDescription)")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            Lab.log("listener: no microphone input")
            self.request = nil
            finish()
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            Lab.log("listener: microphone didn't start: \(error.localizedDescription)")
            input.removeTap(onBus: 0)
            self.request = nil
            finish()
            return
        }
        Lab.log("listener: listening")

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.request === request else { return }
                if let result {
                    self.heard = result.bestTranscription.formattedString
                    self.onWords?(self.heard)
                    self.restartSilenceTimer()
                    if result.isFinal { self.stop(deliver: true) }
                } else if error != nil {
                    self.stop(deliver: true)
                }
            }
        }
        limit = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in self?.stop(deliver: true) }
        silence = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in self?.stop(deliver: true) }
    }

    private func restartSilenceTimer() {
        silence?.invalidate()
        silence = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in self?.stop(deliver: true) }
    }

    /// Stops listening. With `deliver`, hands over what was heard.
    func stop(deliver: Bool) {
        fake?.invalidate()
        fake = nil
        silence?.invalidate()
        limit?.invalidate()
        if request != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
            Lab.log("listener: stopped, heard \u{201C}\(heard)\u{201D}")
        }
        if deliver { finish() }
    }

    private func finish() {
        let done = onDone
        onWords = nil
        onDone = nil
        done?(heard)
    }

    /// Plays a sentence in word by word, in place of the microphone.
    private func speak(_ sentence: String) {
        let parts = sentence.split(separator: " ").map(String.init)
        var index = 0
        fake = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self else { return }
            if index < parts.count {
                self.heard = parts[0...index].joined(separator: " ")
                self.onWords?(self.heard)
                index += 1
            } else {
                self.stop(deliver: true)
            }
        }
    }
}
