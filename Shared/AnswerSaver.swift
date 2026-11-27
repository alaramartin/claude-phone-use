import EventKit
import Foundation

/// Adds an answer's reminder or calendar event with EventKit. The chat card
/// adds it itself when the app already has access. Otherwise the card hands
/// it to the app, since only the app can ask for access, and the card then
/// shares what the app was given.
enum AnswerSaver {
    private static let store = EKEventStore()

    /// The usage description iOS needs before it asks for access to `kind`.
    private static func usageKey(for kind: EKEntityType) -> String {
        kind == .reminder ? "NSRemindersFullAccessUsageDescription" : "NSCalendarsWriteOnlyAccessUsageDescription"
    }

    static func hasAccess(for kind: EKEntityType) -> Bool {
        let status = EKEventStore.authorizationStatus(for: kind)
        return status == .fullAccess || (kind == .event && status == .writeOnly)
    }

    /// Asks for access when iOS hasn't asked yet. Only the app can show the
    /// question.
    static func requestAccess(for kind: EKEntityType) async -> Bool {
        if hasAccess(for: kind) { return true }
        guard Bundle.main.object(forInfoDictionaryKey: usageKey(for: kind)) != nil else {
            NSLog("PhoneUseSaver %@ is missing, so access can't be asked for", usageKey(for: kind))
            return false
        }
        do {
            return kind == .reminder
                ? try await store.requestFullAccessToReminders()
                : try await store.requestWriteOnlyAccessToEvents()
        } catch {
            NSLog("PhoneUseSaver access request failed: %@", "\(error)")
            return false
        }
    }

    /// Saves a reminder or event and returns the word for its button.
    static func save(_ action: AnswerAction) -> String {
        do {
            switch action {
            case .reminder(let title, let due):
                let reminder = EKReminder(eventStore: store)
                reminder.title = title
                reminder.calendar = store.defaultCalendarForNewReminders()
                if let due {
                    reminder.dueDateComponents = Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute], from: due)
                    reminder.addAlarm(EKAlarm(absoluteDate: due))
                }
                try store.save(reminder, commit: true)
                NSLog("PhoneUseSaver reminder added, due %@", due.map { "\($0)" } ?? "none")
                return "Reminder added"
            case .event(let title, let start, let end):
                let event = EKEvent(eventStore: store)
                event.title = title
                event.startDate = start
                event.endDate = end ?? start.addingTimeInterval(60 * 60)
                event.calendar = store.defaultCalendarForNewEvents
                try store.save(event, span: .thisEvent, commit: true)
                NSLog("PhoneUseSaver event added, starting %@", "\(start)")
                return "Added to Calendar"
            default:
                return "Couldn't add it"
            }
        } catch {
            NSLog("PhoneUseSaver saving failed: %@", "\(error)")
            return "Couldn't add it"
        }
    }
}

extension AnswerAction {
    /// The EventKit kind a reminder or event needs access to.
    var entityType: EKEntityType? {
        switch self {
        case .reminder: return .reminder
        case .event: return .event
        default: return nil
        }
    }

    /// A reminder or event written as a link, for handing it to the app.
    var handoffURL: URL? {
        var parts = URLComponents()
        parts.scheme = "phoneuse-add"
        switch self {
        case .reminder(let title, let due):
            parts.host = "reminder"
            parts.queryItems = [URLQueryItem(name: "title", value: title)]
                + (due.map { [URLQueryItem(name: "start", value: String($0.timeIntervalSince1970))] } ?? [])
        case .event(let title, let start, let end):
            parts.host = "event"
            parts.queryItems = [
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "start", value: String(start.timeIntervalSince1970)),
            ] + (end.map { [URLQueryItem(name: "end", value: String($0.timeIntervalSince1970))] } ?? [])
        default:
            return nil
        }
        return parts.url
    }

    /// Reads a reminder or event back from `handoffURL`.
    init?(handoff url: URL) {
        guard url.scheme == "phoneuse-add",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let title = items.first(where: { $0.name == "title" })?.value
        else { return nil }
        func date(_ name: String) -> Date? {
            items.first { $0.name == name }?.value.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        }
        switch url.host {
        case "reminder":
            self = .reminder(title: title, due: date("start"))
        case "event":
            guard let start = date("start") else { return nil }
            self = .event(title: title, start: start, end: date("end"))
        default:
            return nil
        }
    }
}
