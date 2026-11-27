import ObjectiveC
import UIKit

/// Experiment: make this process report FaceTime's bundle identifier, which
/// is what the proxy's in-call check compares against, to learn whether that
/// is the only gate on the micro floating window.
enum BundleSpoof {
    private static var spoofed = false

    static func pretendToBeFaceTime() {
        guard !spoofed else { return }
        spoofed = true
        let original = class_getInstanceMethod(Bundle.self, #selector(getter: Bundle.bundleIdentifier))
        let replacement = class_getInstanceMethod(Bundle.self, #selector(Bundle.pu_bundleIdentifier))
        if let original, let replacement {
            method_exchangeImplementations(original, replacement)
            Lab.log("bundle: now reporting \(Bundle.main.bundleIdentifier ?? "nil")")
        }
    }
}

extension Bundle {
    @objc fileprivate func pu_bundleIdentifier() -> String? {
        if self === Bundle.main { return "com.apple.facetime" }
        return pu_bundleIdentifier()
    }
}
