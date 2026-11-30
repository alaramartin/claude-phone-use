import Foundation
import Security

/// A "Do it" request from the chat card to the app: what Alara asked and what the answer said.
/// The two run in different processes, so the request is one keychain item in the shared access
/// group, and Darwin notifications say when one is waiting and when the app has taken it.
enum DoIt {
    struct Request: Codable, Equatable {
        var question: String
        var answer: String
        var created: Date
        /// The steps Claude wrote for it, when the card's chat is claude.ai.
        var steps: [String]? = nil
        /// When Do it was tapped in the card.
        var tapped: Date? = nil
        /// How long claude.ai took to write the steps.
        var stepsSeconds: Double? = nil
    }

    /// Posted by the card when it has stored a request.
    static let waiting = "dev.alara.phoneuse.doit.waiting"
    /// Posted by the app when it has taken a request.
    static let taken = "dev.alara.phoneuse.doit.taken"
    /// How long a request waits for the app before it no longer counts.
    static let lifetime: TimeInterval = 120

    private static var base: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.alara.phoneuse.doit",
            kSecAttrAccount as String: "request",
        ]
        if let group = SharedKeychain.group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    @discardableResult
    static func put(_ request: Request) -> OSStatus {
        SecItemDelete(base as CFDictionary)
        guard let data = try? JSONEncoder().encode(request) else { return errSecParam }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// The waiting request, removed as it is read. One older than `lifetime` is dropped.
    static func take() -> Request? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        SecItemDelete(base as CFDictionary)
        guard let request = try? JSONDecoder().decode(Request.self, from: data),
            -request.created.timeIntervalSinceNow < lifetime
        else { return nil }
        return request
    }

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    /// Calls `handler` on the main queue each time `name` is posted, for the life of the process.
    static func observe(_ name: String, _ handler: @escaping () -> Void) {
        let box = Unmanaged.passRetained(Handler(handler)).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), box, { _, observer, _, _, _ in
            guard let observer else { return }
            let handler = Unmanaged<Handler>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { handler.run() }
        }, name as CFString, nil, .deliverImmediately)
    }

    /// Waits up to `seconds` for `name` to be posted.
    static func wait(for name: String, seconds: Double) async -> Bool {
        let flag = Flag()
        observe(name) { flag.set() }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if flag.isSet { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return flag.isSet
    }

    private final class Handler {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    private final class Flag: @unchecked Sendable {
        private var value = false
        private let lock = NSLock()
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }
}
