import AppKit
import Carbon
import Darwin
import Foundation
import TyperetInputMethodCore

struct LiveSystemUninstallBackend: TyperetSystemUninstallBackend {
    var isRoot: Bool {
        geteuid() == 0
    }

    func snapshotBundleProcesses(bundlePath: String) -> [TyperetProcessIdentity] {
        TyperetUninstaller.snapshotOtherBundleProcesses(
            bundleURL: URL(fileURLWithPath: bundlePath, isDirectory: true)
        )
    }

    func unregisterLaunchServices(bundlePath: String) {
        TyperetUninstaller.runHelper(
            executablePath: TyperetUninstallerCore.lsregisterPath,
            arguments: ["-u", bundlePath]
        )
    }

    func removeBundle(atPath path: String) throws {
        _ = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: URL(fileURLWithPath: path))
    }

    func bundleExists(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    func isSymbolicLink(atPath path: String) -> Bool {
        TyperetUninstallerCore.isSymbolicLink(atPath: path)
    }

    func isDirectory(atPath path: String) -> Bool {
        TyperetUninstallerCore.isDirectoryNotSymlink(atPath: path)
    }

    func forgetPackageReceipt(identifier: String) -> Bool {
        let forgetStatus = TyperetUninstaller.runHelper(
            executablePath: TyperetUninstallerCore.pkgutilPath,
            arguments: ["--forget", identifier]
        )
        if forgetStatus == 0 {
            return true
        }
        // Confirm whether the receipt is already absent vs. genuinely stuck.
        let infoStatus = TyperetUninstaller.runHelper(
            executablePath: TyperetUninstallerCore.pkgutilPath,
            arguments: ["--pkg-info", identifier]
        )
        return infoStatus != 0
    }

    func refreshTISInstalledSources() {
        _ = TISCreateInputSourceList(nil, true)
    }
}

enum TyperetUninstallOutcome: Sendable {
    case succeeded(
        bundlePath: String,
        userDataStatus: TyperetUserDataRemovalStatus,
        preservedSharedState: Bool,
        warnings: [String]
    )
    case cancelled
    case failed(String)
}

enum TyperetUninstaller {
    @MainActor
    static var isUninstallInProgress: Bool = false

    static func currentTarget() -> TyperetUninstallTarget {
        TyperetUninstallerCore.resolveTarget(
            bundleURL: Bundle.main.bundleURL,
            homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    @MainActor
    static func performUninstall(
        target: TyperetUninstallTarget,
        removeUserData: Bool,
        completion: @escaping @MainActor (TyperetUninstallOutcome) -> Void
    ) {
        // Snapshot TIS input-source handles on the main thread before removal
        // (read-only; causes zero mutation if the user cancels authentication).
        let snapshottedSources = snapshotTyperetInputSources()
        let homeURL = FileManager.default.homeDirectoryForCurrentUser

        Task { @MainActor in
            let outcome = await Task.detached(priority: .userInitiated) {
                executeUninstallWork(
                    target: target,
                    homeURL: homeURL,
                    removeUserData: removeUserData
                )
            }.value
            if case .succeeded(_, _, let preservedSharedState, _) = outcome,
               !preservedSharedState {
                switchAwayAndDisableTyperetSources(snapshotted: snapshottedSources)
            }
            completion(outcome)
        }
    }

    private static func executeUninstallWork(
        target: TyperetUninstallTarget,
        homeURL: URL,
        removeUserData: Bool
    ) -> TyperetUninstallOutcome {
        // Snapshot sibling processes belonging to this exact bundle BEFORE
        // unlinking the app bundle, because XNU's `proc_pidpath` fails via
        // `vnode_lookup` once the executable path no longer exists on disk.
        let siblingProcesses = snapshotOtherBundleProcesses(bundleURL: target.bundleURL)
        let preserveSharedState = hasAlternateInstallation(for: target, homeDirectoryURL: homeURL)

        switch target {
        case .unsupported(let bundleURL):
            return .failed(TyperetUninstallError.unsupportedBundlePath(bundleURL.path).localizedDescription)

        case .system(let bundleURL):
            let authResult = runPrivilegedSystemUninstall()
            switch authResult {
            case .cancelled:
                return .cancelled
            case .failed(let message):
                return .failed(message)
            case .succeeded(let systemWarnings, let systemSiblings):
                if FileManager.default.fileExists(atPath: bundleURL.path) {
                    return .failed("アプリ本体を削除できませんでした: \(bundleURL.path)")
                }
                let currentPID = getpid()
                let mergedSiblings = Array(Set(siblingProcesses + systemSiblings))
                    .filter { $0.pid != currentPID }
                let cleanup = cleanupAfterBundleRemoval(
                    bundleURL: bundleURL,
                    siblingProcesses: mergedSiblings,
                    homeDirectoryURL: homeURL,
                    removeUserData: removeUserData,
                    preserveSharedState: preserveSharedState
                )
                return .succeeded(
                    bundlePath: bundleURL.path,
                    userDataStatus: cleanup.userDataStatus,
                    preservedSharedState: preserveSharedState,
                    warnings: systemWarnings + cleanup.warnings
                )
            }

        case .userLocal(let bundleURL):
            runHelper(
                executablePath: TyperetUninstallerCore.lsregisterPath,
                arguments: ["-u", bundleURL.path]
            )
            do {
                _ = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: bundleURL)
                if FileManager.default.fileExists(atPath: bundleURL.path) {
                    return .failed("アプリ本体を削除できませんでした: \(bundleURL.path)")
                }
                let cleanup = cleanupAfterBundleRemoval(
                    bundleURL: bundleURL,
                    siblingProcesses: siblingProcesses,
                    homeDirectoryURL: homeURL,
                    removeUserData: removeUserData,
                    preserveSharedState: preserveSharedState
                )
                return .succeeded(
                    bundlePath: bundleURL.path,
                    userDataStatus: cleanup.userDataStatus,
                    preservedSharedState: preserveSharedState,
                    warnings: cleanup.warnings
                )
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Private helpers

    private enum PrivilegedUninstallResult {
        case succeeded(warnings: [String], siblingProcesses: [TyperetProcessIdentity])
        case cancelled
        case failed(String)
    }

    private struct CleanupResult {
        let userDataStatus: TyperetUserDataRemovalStatus
        let warnings: [String]
    }

    private static func hasAlternateInstallation(
        for target: TyperetUninstallTarget,
        homeDirectoryURL: URL
    ) -> Bool {
        guard let alternateURL = TyperetUninstallerCore.alternateInstallURL(
            for: target,
            homeDirectoryURL: homeDirectoryURL
        ) else {
            return false
        }
        return TyperetUninstallerCore.isDirectoryNotSymlink(atPath: alternateURL.path)
    }

    private static func runPrivilegedSystemUninstall() -> PrivilegedUninstallResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", TyperetUninstallerCore.privilegedUninstallAppleScript]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return .failed("管理者認証の起動に失敗しました: \(error.localizedDescription)")
        }

        // Read both pipes before waiting so neither buffer can block process exit.
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdoutText = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderrText = String(data: stderrData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus == 0 {
            let warnings = TyperetUninstallerCore.parseSystemUninstallWarnings(stdout: stdoutText)
            let siblings = TyperetUninstallerCore.parseSystemUninstallSiblings(stdout: stdoutText)
            return .succeeded(warnings: warnings, siblingProcesses: siblings)
        }
        if TyperetUninstallerCore.isAdminCancellation(
            exitCode: process.terminationStatus,
            stderr: stderrText
        ) {
            return .cancelled
        }
        let detail = stderrText.isEmpty ? "終了コード \(process.terminationStatus)" : stderrText
        return .failed("アンインストールに失敗しました（\(detail)）")
    }

    private static func cleanupAfterBundleRemoval(
        bundleURL: URL,
        siblingProcesses: [TyperetProcessIdentity],
        homeDirectoryURL: URL,
        removeUserData: Bool,
        preserveSharedState: Bool
    ) -> CleanupResult {
        TyperetBoundarySplitterClient.shared.stop()
        terminateVerifiedProcesses(siblingProcesses)
        runHelper(
            executablePath: TyperetUninstallerCore.lsregisterPath,
            arguments: ["-u", bundleURL.path]
        )

        var warnings: [String] = []
        for url in TyperetUninstallerCore.sharedAuxiliaryCleanupURLs(
            homeDirectoryURL: homeDirectoryURL,
            preserveSharedState: preserveSharedState
        ) {
            do {
                _ = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: url)
            } catch {
                warnings.append("\(url.path): \(error.localizedDescription)")
            }
        }

        let userDataStatus: TyperetUserDataRemovalStatus
        if removeUserData {
            let configURL = TyperetUninstallerCore.userConfigDirectoryURL(homeDirectoryURL: homeDirectoryURL)
            do {
                _ = try TyperetUninstallerCore.removeItemSafelyIfPresent(at: configURL)
                userDataStatus = .removed
            } catch {
                userDataStatus = .failed
                warnings.append("\(configURL.path): \(error.localizedDescription)")
            }
        } else {
            userDataStatus = .notRequested
        }

        return CleanupResult(userDataStatus: userDataStatus, warnings: warnings)
    }

    /// Captures PIDs and start timestamps of other running processes launched
    /// from the exact bundle (including nested helpers such as `TyperetSetup.app`
    /// and `typeret-boundary-splitter`) before unlinking the bundle from disk.
    static func snapshotOtherBundleProcesses(bundleURL: URL) -> [TyperetProcessIdentity] {
        let prefix = bundleURL.standardizedFileURL.path + "/Contents/"
        let currentPID = getpid()

        let byteCount = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard byteCount > 0 else { return [] }
        let capacity = Int(byteCount) / MemoryLayout<pid_t>.stride + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &pids,
            Int32(capacity * MemoryLayout<pid_t>.stride)
        )
        guard actualBytes > 0 else { return [] }
        let count = Int(actualBytes) / MemoryLayout<pid_t>.stride

        var identities: [TyperetProcessIdentity] = []
        // PROC_PIDPATHINFO_MAXSIZE is defined as (4 * MAXPATHLEN) in <sys/proc_info.h>.
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0, pid != currentPID else { continue }
            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard pathLen > 0 else { continue }
            let executablePath = String(cString: pathBuffer)
            guard executablePath.hasPrefix(prefix),
                  let identity = processIdentity(for: pid)
            else {
                continue
            }
            identities.append(identity)
        }
        return identities
    }

    /// Re-verifies each snapshotted process's start timestamp before sending
    /// `SIGKILL` so PID reuse cannot hit an unrelated process.
    private static func terminateVerifiedProcesses(_ identities: [TyperetProcessIdentity]) {
        let currentPID = getpid()
        for expected in identities {
            guard expected.pid != currentPID,
                  let live = processIdentity(for: expected.pid),
                  live.startSec == expected.startSec,
                  live.startUsec == expected.startUsec
            else {
                continue
            }
            _ = kill(expected.pid, SIGKILL)
        }
    }

    private static func processIdentity(for pid: pid_t) -> TyperetProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size else {
            return nil
        }
        return TyperetProcessIdentity(
            pid: pid,
            startSec: info.pbi_start_tvsec,
            startUsec: info.pbi_start_tvusec
        )
    }

    @MainActor
    private static func snapshotTyperetInputSources() -> [TISInputSource] {
        var collected: [TISInputSource] = []
        var seenIDs: Set<String> = []
        let targetIDs = [
            TyperetInputSourceRegistrarCore.japaneseInputSourceID,
            TyperetInputSourceRegistrarCore.romanInputSourceID,
            TyperetInputSourceRegistrarCore.bundleID,
        ]
        for id in targetIDs {
            let properties = [kTISPropertyInputSourceID as String: id as CFString] as CFDictionary
            if let list = TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource] {
                for source in list {
                    if let sourceID = inputSourceID(source), seenIDs.insert(sourceID).inserted {
                        collected.append(source)
                    }
                }
            }
        }
        return collected
    }

    @MainActor
    private static func switchAwayAndDisableTyperetSources(snapshotted: [TISInputSource]) {
        if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let currentID = inputSourceID(current),
           currentID.hasPrefix(TyperetInputSourceRegistrarCore.bundleID) {
            if let fallback = findFallbackKeyboardInputSource() {
                _ = TISSelectInputSource(fallback)
            }
        }

        var toDisable = snapshotted
        var seenIDs = Set(snapshotted.compactMap(inputSourceID))
        for source in snapshotTyperetInputSources() {
            if let id = inputSourceID(source), seenIDs.insert(id).inserted {
                toDisable.append(source)
            }
        }
        for source in toDisable {
            _ = TISDisableInputSource(source)
        }
    }

    @MainActor
    private static func findFallbackKeyboardInputSource() -> TISInputSource? {
        let properties = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as CFString,
            kTISPropertyInputSourceIsSelectCapable as String: kCFBooleanTrue!,
        ] as CFDictionary
        guard let list = TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }
        var firstNonTyperet: TISInputSource?
        for source in list {
            guard let id = inputSourceID(source),
                  !id.hasPrefix(TyperetInputSourceRegistrarCore.bundleID)
            else {
                continue
            }
            if firstNonTyperet == nil {
                firstNonTyperet = source
            }
            if let asciiPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable),
               Unmanaged<CFBoolean>.fromOpaque(asciiPtr).takeUnretainedValue() == kCFBooleanTrue {
                return source
            }
        }
        return firstNonTyperet
    }

    @MainActor
    private static func inputSourceID(_ source: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    @discardableResult
    static func runHelper(executablePath: String, arguments: [String]) -> Int32 {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return -1
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
