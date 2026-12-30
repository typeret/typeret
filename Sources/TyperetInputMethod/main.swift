import AppKit
import Darwin
import InputMethodKit
import TyperetInputMethodCore

if let exitCode = TyperetInputSourceCLI.handleIfRequested() {
    exit(exitCode)
}

private let fallbackBundleID = "app.typeret.inputmethod.typeret"
private let onboardingMode = TyperetInputSourceCLI.isOnboardingRequested()

let application = NSApplication.shared
let delegate = TyperetApplicationDelegate(onboardingMode: onboardingMode)
application.delegate = delegate
application.setActivationPolicy(onboardingMode ? .regular : .accessory)
application.run()

final class TyperetApplicationDelegate: NSObject, NSApplicationDelegate {
    private let onboardingMode: Bool
    private var server: IMKServer?
    private var onboardingController: TyperetOnboardingWindowController?

    init(onboardingMode: Bool) {
        self.onboardingMode = onboardingMode
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if onboardingMode {
            Task { @MainActor in
                let controller = TyperetOnboardingWindowController(terminateOnClose: true)
                self.onboardingController = controller
                controller.showAndActivate()
            }
            return
        }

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
        TyperetUpdateController.shared.startBackgroundSchedulerIfNeeded()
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
        if !onboardingMode {
            TyperetUpdateController.shared.stop()
            TyperetBoundarySplitterClient.shared.stop()
        }
    }
}
