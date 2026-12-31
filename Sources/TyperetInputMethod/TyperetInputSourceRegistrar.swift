import Carbon
import Darwin
import Foundation
import TyperetInputMethodCore

private struct SystemTISRegistrationBackend: TyperetTISRegistrationBackend {
    func isSourceEnabled(id: String) -> Bool {
        guard let source = findSource(id: id, includeAllInstalled: false) else {
            return false
        }
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) else {
            return true
        }
        return Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue() == kCFBooleanTrue
    }

    func isSourceInstalled(id: String) -> Bool {
        findSource(id: id, includeAllInstalled: true) != nil
    }

    func registerInputSource(bundleURL: URL) -> Int32 {
        TISRegisterInputSource(bundleURL as CFURL)
    }

    func enableInputSource(id: String) -> Int32? {
        guard let source = findSource(id: id, includeAllInstalled: true) else {
            return nil
        }
        return TISEnableInputSource(source)
    }

    func disableInputSource(id: String) -> Int32? {
        guard let source = findSource(id: id, includeAllInstalled: false)
            ?? findSource(id: id, includeAllInstalled: true)
        else {
            return nil
        }
        return TISDisableInputSource(source)
    }

    func sleep(milliseconds: Int) {
        guard milliseconds > 0 else { return }
        Thread.sleep(forTimeInterval: Double(milliseconds) / 1000.0)
    }

    private func findSource(id: String, includeAllInstalled: Bool) -> TISInputSource? {
        let properties = [kTISPropertyInputSourceID as String: id as CFString] as CFDictionary
        guard let unmanagedList = TISCreateInputSourceList(properties, includeAllInstalled) else {
            return nil
        }
        let list = unmanagedList.takeRetainedValue() as NSArray
        guard let first = list.firstObject else {
            return nil
        }
        return (first as! TISInputSource)
    }
}

enum TyperetInputSourceCLI {
    /// Handles headless input-source CLI modes before AppKit / IMKServer starts.
    /// Returns the process exit code when handled, or `nil` when normal IMKServer
    /// startup should proceed.
    static func handleIfRequested(arguments: [String] = CommandLine.arguments) -> Int32? {
        guard let command = TyperetInputSourceCLICommand.parse(arguments: arguments) else {
            return nil
        }
        let backend = SystemTISRegistrationBackend()
        switch command {
        case .uninstallSystem:
            let uninstallBackend = LiveSystemUninstallBackend()
            switch TyperetUninstallerCore.runSystemUninstall(
                bundleURL: Bundle.main.bundleURL,
                backend: uninstallBackend
            ) {
            case .success(let report):
                for line in report.outputLines {
                    print(line)
                }
                fflush(stdout)
                return 0
            case .failure(let error):
                fputs("typeret uninstall-system: \(error.localizedDescription)\n", stderr)
                fflush(stderr)
                return 1
            }
        case .refreshSystemCache:
            let report = TyperetInputSourceRegistrarCore.refreshSystemCache(
                bundleURL: Bundle.main.bundleURL,
                backend: backend
            )
            print(report.logLine)
            fflush(stdout)
            return report.japaneseDiscovered ? 0 : 1
        case .checkEnabled:
            let report = TyperetInputSourceRegistrarCore.checkEnabled(backend: backend)
            print(report.logLine)
            fflush(stdout)
            return report.isSatisfied ? 0 : 1
        case .register(var options):
            // On macOS 27+, TISEnableInputSource opens an interactive System Settings
            // consent sheet immediately. Defer interactive enablement to TyperetSetup.app
            // so Installer.app finishes cleanly without a premature modal sheet behind it.
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
                options.skipInteractiveEnable = true
            }
            let report = TyperetInputSourceRegistrarCore.run(
                bundleURL: Bundle.main.bundleURL,
                options: options,
                backend: backend
            )
            print(report.logLine)
            fflush(stdout)
            return report.outcome.isSuccess ? 0 : 1
        }
    }
}
