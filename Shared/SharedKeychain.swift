import Foundation

/// The keychain access group the app and its extensions share.
enum SharedKeychain {
    /// The group, with the team prefix filled in at build time. It is in each
    /// target's Info.plist under `PhoneUseKeychainGroup`.
    static var group: String? {
        Bundle.main.object(forInfoDictionaryKey: "PhoneUseKeychainGroup") as? String
    }
}
