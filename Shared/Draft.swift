import Foundation
import Security

/// Claude's latest answer, kept for the Claude keyboard to type into any text
/// field. It is one keychain item in the shared access group, overwritten by
/// each new answer.
enum Draft {
    /// What reading the latest answer found.
    enum Lookup {
        case found(String, written: Date)
        case empty
        /// The keychain refused the read, with its status.
        case unreadable(OSStatus)
    }

    private static let service = "dev.alara.phoneuse.draft"
    private static let account = "latest"

    private static var base: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = SharedKeychain.group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Stores `text` as the latest answer. Returns the keychain status,
    /// `errSecSuccess` when it worked.
    @discardableResult
    static func put(_ text: String) -> OSStatus {
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = Data(text.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// The latest answer and when it was written.
    static func latest() -> Lookup {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: break
        case errSecItemNotFound: return .empty
        default: return .unreadable(status)
        }
        guard let item = result as? [String: Any],
            let data = item[kSecValueData as String] as? Data,
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { return .empty }
        let written = item[kSecAttrCreationDate as String] as? Date ?? .distantPast
        return .found(text, written: written)
    }
}
