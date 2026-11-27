import Foundation
import Vision

/// Reads the text in a screenshot with Vision and puts it in reading order.
enum ScreenReader {
    /// How much of the screen text is kept. The on-device model's context is
    /// about 4,000 tokens, shared by the screen text and the conversation.
    static let budget = 6000
    /// The chat notification's `userInfo` key for text read before the card
    /// opens.
    static let userInfoKey = "screenText"

    enum Outcome {
        /// The recognized text, cut to `budget`, and how long recognition took.
        case text(String, seconds: Double)
        case failed(String)
    }

    /// Recognizes the text in `data`. This is slow (one to two seconds for a
    /// full screen), so call it off the main thread.
    static func read(_ data: Data) -> Outcome {
        let start = Date()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: data, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return .failed(error.localizedDescription)
        }
        let lines = inReadingOrder(request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return .text(trimmed(lines), seconds: Date().timeIntervalSince(start))
    }

    /// Recognizes the text in `data`, giving up after `limit` seconds. The
    /// recognition keeps running in the background after a give-up, but its
    /// result is dropped.
    static func read(_ data: Data, within limit: Double) async -> Outcome? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Outcome?, Never>) in
            let lock = NSLock()
            var done = false
            let finish: (Outcome?) -> Void = { outcome in
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return }
                done = true
                continuation.resume(returning: outcome)
            }
            DispatchQueue.global(qos: .userInitiated).async { finish(read(data)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { finish(nil) }
        }
    }

    /// Sorts text boxes top to bottom, and left to right within a row. Boxes
    /// whose vertical centres are close count as one row.
    private static func inReadingOrder(_ boxes: [VNRecognizedTextObservation]) -> [VNRecognizedTextObservation] {
        let sorted = boxes.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[VNRecognizedTextObservation]] = []
        for box in sorted {
            if let last = rows.last?.last,
                abs(last.boundingBox.midY - box.boundingBox.midY) < min(last.boundingBox.height, box.boundingBox.height) / 2
            {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.flatMap { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
    }

    private static func trimmed(_ lines: [String]) -> String {
        var text = ""
        for line in lines {
            if text.count + line.count + 1 > budget { break }
            text += line + "\n"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
