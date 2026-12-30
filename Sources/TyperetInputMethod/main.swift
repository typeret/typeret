import AppKit
import Darwin
import InputMethodKit
import TyperetInputMethodCore

if let exitCode = TyperetInputSourceCLI.handleIfRequested() {
    exit(exitCode)
}

private let fallbackBundleID = "app.typeret.inputmethod.typeret"

let application = NSApplication.shared
let delegate = TyperetApplicationDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()

final class TyperetApplicationDelegate: NSObject, NSApplicationDelegate {
    private var server: IMKServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? fallbackBundleID
        let connectionName = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String
        server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier)
        TyperetAutoDictionaryCoordinator.shared.configureCallbacks(
            onNewSuggestions: { suggestions in
                Task { @MainActor in
                    TyperetAutoDictionaryBannerController.shared.enqueue(suggestions)
                }
            },
            onLogEvent: { event, data in
                TyperetLogger.shared.info(event: event, component: "dictionary", data: data)
            }
        )
        if let configuration = try? TyperetFTConfiguration.load(), configuration.autoChunkEnabled {
            TyperetBoundarySplitterClient.shared.warmupIfAvailable()
        }
        TyperetLogger.shared.info(
            event: "app.started",
            component: "app",
            data: [
                "bundle_id": bundleIdentifier,
                "connection_name": connectionName ?? NSNull(),
                "server_available": server != nil
            ]
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        TyperetBoundarySplitterClient.shared.stop()
    }
}
