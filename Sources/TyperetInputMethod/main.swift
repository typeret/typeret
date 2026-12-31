import AppKit
import ApplicationServices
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
    private var setupStatusRequestObserver: NSObjectProtocol?
    private var setupOpenSettingsObserver: NSObjectProtocol?
    private var lastHandledOpenSettingsRequestID: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? fallbackBundleID
        let connectionName = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String
        server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier)
        registerSetupIPCObservers()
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
        if let setupStatusRequestObserver {
            DistributedNotificationCenter.default().removeObserver(setupStatusRequestObserver)
            self.setupStatusRequestObserver = nil
        }
        if let setupOpenSettingsObserver {
            DistributedNotificationCenter.default().removeObserver(setupOpenSettingsObserver)
            self.setupOpenSettingsObserver = nil
        }
        TyperetUpdateController.shared.stop()
        TyperetBoundarySplitterClient.shared.stop()
    }

    private func registerSetupIPCObservers() {
        let ownBundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        let center = DistributedNotificationCenter.default()
        setupStatusRequestObserver = center.addObserver(
            forName: TyperetSetupIPC.requestStatusNotification,
            object: ownBundlePath,
            queue: .main
        ) { [weak self] _ in
            self?.postSetupStatus(bundlePath: ownBundlePath)
        }
        setupOpenSettingsObserver = center.addObserver(
            forName: TyperetSetupIPC.requestOpenSettingsNotification,
            object: ownBundlePath,
            queue: .main
        ) { [weak self] notification in
            let requestID = notification.userInfo?[TyperetSetupIPC.requestIDUserInfoKey] as? String
            if let requestID, let self, self.lastHandledOpenSettingsRequestID == requestID {
                return
            }
            self?.lastHandledOpenSettingsRequestID = requestID
            Task { @MainActor in
                TyperetSettingsWindowController.shared.showWindow(nil, selecting: .general)
            }
        }
        // Broadcast initial status immediately in case TyperetSetup.app is already listening.
        postSetupStatus(bundlePath: ownBundlePath)
    }

    private func postSetupStatus(bundlePath: String) {
        DistributedNotificationCenter.default().postNotificationName(
            TyperetSetupIPC.statusResponseNotification,
            object: bundlePath,
            userInfo: [
                TyperetSetupIPC.accessibilityGrantedUserInfoKey: AXIsProcessTrusted()
            ],
            deliverImmediately: true
        )
    }
}
