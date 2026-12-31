import Foundation

public enum TyperetSetupIPC {
    public static let setupBundleIdentifier = "app.typeret.setup"
    public static let setupRelativeAppPath = "Contents/Helpers/TyperetSetup.app"

    public static let requestStatusNotification = Notification.Name("app.typeret.inputmethod.setup.requestStatus")
    public static let statusResponseNotification = Notification.Name("app.typeret.inputmethod.setup.statusResponse")
    public static let requestOpenSettingsNotification = Notification.Name("app.typeret.inputmethod.setup.openSettings")
    public static let accessibilityGrantedUserInfoKey = "accessibilityGranted"
    public static let requestIDUserInfoKey = "requestID"

    /// Resolves the enclosing `TyperetInputMethod.app` URL from a nested
    /// `.../TyperetInputMethod.app/Contents/Helpers/TyperetSetup.app` URL.
    public static func resolveParentIMEBundleURL(
        setupBundleURL: URL,
        fallbackURL: URL = URL(fileURLWithPath: TyperetUninstallerCore.systemBundlePath, isDirectory: true)
    ) -> URL {
        let normalized = setupBundleURL.standardizedFileURL
        let helpersDir = normalized.deletingLastPathComponent()
        let contentsDir = helpersDir.deletingLastPathComponent()
        let parentApp = contentsDir.deletingLastPathComponent()
        if helpersDir.lastPathComponent == "Helpers",
           contentsDir.lastPathComponent == "Contents",
           parentApp.pathExtension == "app" {
            return parentApp.standardizedFileURL
        }
        return fallbackURL.standardizedFileURL
    }

    public static func setupAppURL(insideIMEBundle imeBundleURL: URL) -> URL {
        imeBundleURL
            .standardizedFileURL
            .appendingPathComponent(setupRelativeAppPath, isDirectory: true)
    }
}
