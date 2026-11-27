import Foundation
import Security

/// Hands the text read from a screenshot from the app to the chat card. The
/// two run in different processes, so the text goes through a keychain access
/// group both of them are entitled to, as one item per ask.
enum ScreenDrop {
    /// The chat notification's `userInfo` key for the ask's id.
    static let askIDKey = "askID"
    /// How long an item is kept before the next write deletes it.
    static let lifetime: TimeInterval = 5 * 60

    private static let service = "dev.alara.phoneuse.screen"

    /// The access group, with the team prefix filled in at build time. It is
    /// in each target's Info.plist under `PhoneUseKeychainGroup`.
    private static var group: String? {
        Bundle.main.object(forInfoDictionaryKey: "PhoneUseKeychainGroup") as? String
    }

    private static func base(_ id: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        if let id { query[kSecAttrAccount as String] = id }
        return query
    }

    /// Stores `text` for the ask `id`, and deletes items left from earlier
    /// asks. Returns the keychain status, `errSecSuccess` when it worked.
    @discardableResult
    static func put(_ text: String, for id: String) -> OSStatus {
        removeOld()
        SecItemDelete(base(id) as CFDictionary)
        var item = base(id)
        item[kSecValueData as String] = Data(text.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// The text for the ask `id`, if the app has stored it.
    static func take(for id: String) -> String? {
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Waits for the text for `id`, looking every 0.1 s for up to `limit`
    /// seconds.
    static func wait(for id: String, limit: TimeInterval) async -> String? {
        let deadline = Date().addingTimeInterval(limit)
        while true {
            if let text = take(for: id) { return text }
            if Date() >= deadline { return nil }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static func removeOld() {
        var query = base()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let items = result as? [[String: Any]]
        else { return }
        let cutoff = Date().addingTimeInterval(-lifetime)
        for item in items {
            guard let created = item[kSecAttrCreationDate as String] as? Date, created < cutoff,
                let account = item[kSecAttrAccount as String] as? String
            else { continue }
            SecItemDelete(base(account) as CFDictionary)
        }
    }
}
