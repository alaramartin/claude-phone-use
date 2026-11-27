import Foundation

/// Canned answers that stand in for a model.
enum ScriptedReplies {
    static func reply(to question: String) -> String {
        let lowered = question.lowercased()
        if lowered.contains("explain") {
            return "It says the plan changed and they'd like an answer today."
        }
        if lowered.contains("respon") || lowered.contains("reply") || lowered.contains("write") {
            return "How about: \u{201C}Sounds good, see you at 7!\u{201D}"
        }
        return "Got it: \u{201C}\(question)\u{201D}. I'm on scripted replies for now."
    }
}
