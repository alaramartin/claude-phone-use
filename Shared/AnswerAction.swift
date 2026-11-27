import Foundation
import FoundationModels

/// Something the card can do with an answer in another app. The card only
/// carries it out when the user taps its button.
enum AnswerAction {
    case message(body: String, to: String?)
    case email(to: String?, subject: String, body: String)
    case call(String)
    case directions(String)
    case search(String)
    case link(URL)
    case reminder(title: String, due: Date?)
    case event(title: String, start: Date, end: Date?)

    /// The button's label.
    var label: String {
        switch self {
        case .message: return "Open in Messages"
        case .email: return "Email it"
        case .call(let number): return "Call \(number)"
        case .directions: return "Directions"
        case .search: return "Search the web"
        case .link: return "Open link"
        case .reminder: return "Add reminder"
        case .event: return "Add to Calendar"
        }
    }

    /// The URL that carries the action out, for every kind except reminders
    /// and events.
    var url: URL? {
        switch self {
        case .message(let body, let to):
            return URL(string: "sms:\(to.map(Self.encode) ?? "")&body=\(Self.encode(body))")
        case .email(let to, let subject, let body):
            return URL(string: "mailto:\(to.map(Self.encode) ?? "")?subject=\(Self.encode(subject))&body=\(Self.encode(body))")
        case .call(let number):
            return URL(string: "tel:\(number.filter { $0.isNumber || $0 == "+" })")
        case .directions(let place):
            return URL(string: "https://maps.apple.com/?daddr=\(Self.encode(place))")
        case .search(let query):
            return URL(string: "https://www.google.com/search?q=\(Self.encode(query))")
        case .link(let url):
            return url
        case .reminder, .event:
            return nil
        }
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

/// The model's choice of action, in the shape guided generation fills in.
@Generable(description: "At most one action to offer with an answer")
struct ActionChoice {
    @Guide(
        description: "The kind of action, or none",
        .anyOf(["none", "message", "email", "call", "directions", "search", "link", "reminder", "event"]))
    var kind: String
    @Guide(description: "For message or email: the phone number, email address or name of the person, exactly as written on the screen")
    var recipient: String?
    @Guide(description: "For email: a short subject line")
    var subject: String?
    @Guide(description: "For call: the phone number exactly as written on the screen or in the answer")
    var number: String?
    @Guide(description: "For directions: the place or address")
    var place: String?
    @Guide(description: "For search: what to search the web for")
    var query: String?
    @Guide(description: "For link: a web address copied exactly from the screen text or the answer")
    var link: String?
    @Guide(description: "Needed for reminder and event: a short title of what it is, without the date or time")
    var title: String?
    @Guide(description: "For reminder or event: when it starts, in the user's words, such as tomorrow at 9am")
    var start: String?
    @Guide(description: "For event: when it ends, in the user's words, if they said")
    var end: String?
}

/// Picks at most one action for an answer, with its own short request to the
/// on-device model, made after the answer is finished.
enum ActionPicker {
    static let instructions = """
        You decide whether an answer about the user's phone screen comes with one action in another app. \
        Most answers need none: choose none unless the user asked for something to be written to someone, \
        sent, called, found, saved, scheduled or opened. \
        message: the answer is a text to send to someone. email: the answer is an email to send. \
        call: the user wants to call a number shown. directions: the user wants to go somewhere. \
        search: the user wants to look something up on the web. link: the user wants to open a link shown. \
        reminder: the user wants to be reminded of something. event: the user wants something in their calendar. \
        Never make up a phone number, email address or link.
        """

    /// How much of the screen text goes with the request.
    static let screenLimit = 1500

    static func pick(question: String, answer: String, screenText: String) async -> AnswerAction? {
        guard case .available = Brain.model.availability else { return nil }
        let session = LanguageModelSession(model: Brain.model, instructions: instructions)
        let now = Date()
        let prompt = """
            Now: \(Self.stamp.string(from: now)), \(now.formatted(Date.FormatStyle().weekday(.wide)))
            Screen text:
            \(String(screenText.prefix(screenLimit)))

            Question: \(question)
            Answer: \(answer)
            """
        do {
            let choice = try await session.respond(
                to: prompt, generating: ActionChoice.self, options: GenerationOptions(sampling: .greedy)
            ).content
            NSLog("PhoneUseChat action choice %@, title %@, start %@", choice.kind, choice.title ?? "none", choice.start ?? "none")
            return action(
                from: choice, question: question, answer: answer, source: screenText + "\n" + answer + "\n" + question)
        } catch {
            NSLog("PhoneUseChat action request failed: %@", "\(error)")
            return nil
        }
    }

    /// Turns the model's choice into an action, dropping anything it would
    /// have had to invent.
    static func action(from choice: ActionChoice, question: String, answer: String, source: String) -> AnswerAction? {
        func value(_ text: String?) -> String? {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let digitsInSource = source.filter(\.isNumber)
        func appears(_ number: String) -> Bool {
            let digits = number.filter(\.isNumber)
            return digits.count >= 3 && digitsInSource.contains(digits)
        }
        func address(_ text: String?) -> String? {
            guard let text = value(text) else { return nil }
            if text.contains("@"), source.localizedCaseInsensitiveContains(text) { return text }
            if text.filter(\.isNumber).count >= 7, appears(text) { return text }
            return nil
        }

        switch choice.kind {
        case "message":
            return .message(body: answer, to: address(choice.recipient))
        case "email":
            let to = address(choice.recipient).flatMap { $0.contains("@") ? $0 : nil }
            let (written, body) = Self.splitSubject(answer)
            return .email(to: to, subject: written ?? value(choice.subject) ?? "", body: body)
        case "call":
            guard let number = value(choice.number), number.filter(\.isNumber).count >= 3, appears(number) else { return nil }
            return .call(number)
        case "directions":
            return value(choice.place).map { .directions($0) }
        case "search":
            return value(choice.query).map { .search($0) }
        case "link":
            guard let text = value(choice.link), source.contains(text) else { return nil }
            let full = text.contains("://") ? text : "https://\(text)"
            guard let url = URL(string: full), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host != nil
            else { return nil }
            return .link(url)
        case "reminder":
            guard let title = value(choice.title) else { return nil }
            return .reminder(title: title, due: Self.when(question, choice.start)?.start)
        case "event":
            guard let title = value(choice.title), let when = Self.when(question, choice.start) else { return nil }
            let end = (value(choice.end).flatMap { Self.when($0)?.start } ?? when.end).flatMap { $0 > when.start ? $0 : nil }
            return .event(title: title, start: when.start, end: end)
        default:
            return nil
        }
    }

    /// Takes a "Subject:" line at the top of a drafted email out of the body,
    /// so it goes in the subject field.
    static func splitSubject(_ answer: String) -> (subject: String?, body: String) {
        var lines = answer.components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return (nil, answer)
        }
        let first = lines[index].replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces)
        guard first.lowercased().hasPrefix("subject:") else { return (nil, answer) }
        let subject = first.dropFirst("subject:".count).trimmingCharacters(in: .whitespaces)
        lines.removeSubrange(0...index)
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (subject.isEmpty ? nil : subject, body)
    }

    /// The first date and time written in `texts`, read the way Calendar
    /// reads dates in mail, relative to now. The user's own words go first,
    /// since the model is unreliable at working out dates.
    static func when(_ texts: String?...) -> (start: Date, end: Date?)? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        for case let text? in texts {
            let range = NSRange(text.startIndex..., in: text)
            if let match = detector.firstMatch(in: text, range: range), let start = match.date {
                return (start, match.duration > 0 ? start.addingTimeInterval(match.duration) : nil)
            }
        }
        return nil
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
