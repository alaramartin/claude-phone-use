import Foundation
import Security
import WebKit

/// Alara's claude.ai sign-in, shared between the app and the chat card. Each
/// keeps its own web view store, so the claude.ai cookies are copied through
/// a keychain item in the access group both are entitled to. Whichever side
/// loads claude.ai last writes the cookies back, so a session the site
/// refreshes in one is picked up by the other.
enum ClaudeAccount {
    static let claudeHome = URL(string: "https://claude.ai/new")!

    /// The page the card opens. Debug builds can open a stand-in page
    /// instead, set with the app's `-cardPage <url>` launch argument.
    static var home: URL {
        #if DEBUG
        if let page = testPage { return page }
        #endif
        return claudeHome
    }
    static let signIn = URL(string: "https://claude.ai/login")!

    /// Mobile Safari's user agent. claude.ai and its sign-in providers treat
    /// a web view without the Safari token as an unsupported browser.
    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"

    /// The cookie that holds the claude.ai session.
    static let sessionCookie = "sessionKey"

    private static let service = "dev.alara.phoneuse.claude"
    private static let account = "cookies"

    private static var base: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = SharedKeychain.group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    static func isClaude(_ domain: String) -> Bool {
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == "claude.ai" || host.hasSuffix(".claude.ai") || host == "anthropic.com"
            || host.hasSuffix(".anthropic.com")
    }

    /// Whether `cookies` hold a claude.ai session that hasn't expired.
    static func hasSession(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains {
            $0.name == sessionCookie && isClaude($0.domain) && ($0.expiresDate.map { $0 > Date() } ?? true)
        }
    }

    /// The cookies kept in the keychain.
    static func storedCookies() -> [HTTPCookie] {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data,
            let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return [] }
        return list.compactMap { entry in
            var properties: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in entry { properties[HTTPCookiePropertyKey(key)] = value }
            return HTTPCookie(properties: properties)
        }
    }

    /// Keeps the claude.ai cookies among `cookies` in the keychain. Returns
    /// the keychain status, or `errSecItemNotFound` when there were none.
    @discardableResult
    static func store(_ cookies: [HTTPCookie]) -> OSStatus {
        let claude = cookies.filter { isClaude($0.domain) }
        guard !claude.isEmpty else { return errSecItemNotFound }
        let list: [[String: Any]] = claude.map { cookie in
            var entry: [String: Any] = [:]
            for (key, value) in cookie.properties ?? [:] {
                switch value {
                case is String, is Date, is NSNumber: entry[key.rawValue] = value
                case let url as URL: entry[key.rawValue] = url.absoluteString
                default: entry[key.rawValue] = "\(value)"
                }
            }
            return entry
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        else { return errSecParam }
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    #if DEBUG
    private static var pageBase: [String: Any] {
        var query = base
        query[kSecAttrAccount as String] = "test-page"
        return query
    }

    /// The stand-in page for tests, or nil for claude.ai.
    static var testPage: URL? {
        var query = pageBase
        query[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return URL(string: String(decoding: data, as: UTF8.self))
    }

    /// Keeps the app's `-cardPage` launch argument for the card, or clears it.
    static func takeTestPage(from arguments: [String]) {
        SecItemDelete(pageBase as CFDictionary)
        guard let at = arguments.firstIndex(of: "-cardPage"), at + 1 < arguments.count else { return }
        var item = pageBase
        item[kSecValueData as String] = Data(arguments[at + 1].utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
    #endif

    /// Removes the shared cookies, for signing out.
    static func forget() {
        SecItemDelete(base as CFDictionary)
    }

    /// Puts the keychain's cookies into `store`, then calls `done` with
    /// whether a session is among them.
    @MainActor
    static func restore(into store: WKHTTPCookieStore) async -> Bool {
        let cookies = storedCookies()
        for cookie in cookies { await store.setCookie(cookie) }
        return hasSession(cookies)
    }

    /// Copies `store`'s claude.ai cookies to the keychain when they hold a
    /// session. Returns whether they did.
    @MainActor
    @discardableResult
    static func save(from store: WKHTTPCookieStore) async -> Bool {
        let cookies = await store.allCookies()
        guard hasSession(cookies) else { return false }
        Self.store(cookies)
        return true
    }
}
