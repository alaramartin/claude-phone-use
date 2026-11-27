import Foundation
import Security

/// A link the chat card asks the app to open, for when the card can't open
/// it itself. It is one keychain item in the shared access group, taken by
/// the app as soon as the card brings it forward.
enum Handoff {
    /// How long a link waits for the app before it no longer counts.
    static let lifetime: TimeInterval = 60

    private static var base: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.alara.phoneuse.handoff",
            kSecAttrAccount as String: "open",
        ]
        if let group = SharedKeychain.group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    @discardableResult
    static func put(_ url: URL) -> OSStatus {
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = Data(url.absoluteString.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// The waiting link, removed as it is read. A link older than `lifetime`
    /// is dropped.
    static func take() -> URL? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let item = result as? [String: Any]
        else { return nil }
        SecItemDelete(base as CFDictionary)
        let written = item[kSecAttrCreationDate as String] as? Date ?? .distantPast
        guard -written.timeIntervalSinceNow < lifetime,
            let data = item[kSecValueData as String] as? Data,
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        return URL(string: text)
    }
}
