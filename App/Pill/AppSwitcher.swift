import UIKit

/// Brings another app to the front by its bundle identifier.
enum AppSwitcher {
    @discardableResult
    static func open(_ bundleIdentifier: String) -> Bool {
        guard
            let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
            let workspace = workspaceClass.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue()
        else {
            Lab.log("switch to \(bundleIdentifier): no workspace")
            return false
        }
        let sent = PUSendObject(workspace, "openApplicationWithBundleID:", bundleIdentifier as NSString)
        Lab.log("switch to \(bundleIdentifier): sent=\(sent)")
        return sent
    }

    /// Sends this app to the background, which shows the home screen.
    static func goHome() {
        UIApplication.shared.perform(NSSelectorFromString("suspend"))
        Lab.log("switch to the home screen")
    }
}
