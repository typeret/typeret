import Darwin
import Foundation

public enum TyperetUninstallTarget: Equatable, Sendable {
    case system(bundleURL: URL)
    case userLocal(bundleURL: URL)
    case unsupported(bundleURL: URL)

    public var bundleURL: URL {
        switch self {
        case .system(let url), .userLocal(let url), .unsupported(let url):
            return url
        }
    }

    public var requiresAdministratorPrivileges: Bool {
        if case .system = self {
            return true
        }
        return false
    }
}

public enum TyperetUserDataRemovalStatus: Equatable, Sendable {
    case notRequested
    case removed
    case failed
}

public struct TyperetProcessIdentity: Equatable, Hashable, Sendable {
    public var pid: Int32
    public var startSec: UInt64
    public var startUsec: UInt64

    public init(pid: Int32, startSec: UInt64, startUsec: UInt64) {
        self.pid = pid
        self.startSec = startSec
        self.startUsec = startUsec
    }

    public var encodedToken: String {
        "\(pid):\(startSec):\(startUsec)"
    }

    public static func decode(token: String) -> TyperetProcessIdentity? {
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let pid = Int32(parts[0]),
              pid > 0,
              let startSec = UInt64(parts[1]),
              let startUsec = UInt64(parts[2])
        else {
            return nil
        }
        return TyperetProcessIdentity(pid: pid, startSec: startSec, startUsec: startUsec)
    }
}

public struct TyperetSystemUninstallReport: Equatable, Sendable {
    public var removedPath: String
    public var warnings: [String]
    public var siblingProcesses: [TyperetProcessIdentity]

    public init(
        removedPath: String,
        warnings: [String] = [],
        siblingProcesses: [TyperetProcessIdentity] = []
    ) {
        self.removedPath = removedPath
        self.warnings = warnings
        self.siblingProcesses = siblingProcesses
    }

    public var outputLines: [String] {
        var lines = ["typeret uninstall-system: removed=\(removedPath)"]
        for process in siblingProcesses {
            lines.append("\(TyperetUninstallerCore.siblingLinePrefix)\(process.encodedToken)")
        }
        for warning in warnings {
            lines.append("\(TyperetUninstallerCore.warningLinePrefix)\(warning)")
        }
        return lines
    }
}

public enum TyperetUninstallError: Error, Equatable, LocalizedError, Sendable {
    case requiresRoot
    case unsupportedBundlePath(String)
    case bundleNotFound(String)
    case unexpectedSymlink(String)
    case notADirectory(String)
    case removalFailed(String)

    public var errorDescription: String? {
        switch self {
        case .requiresRoot:
            return "システム領域のアンインストールには管理者権限が必要です。"
        case .unsupportedBundlePath(let path):
            return "アンインストール対象外の場所から起動されています: \(path)"
        case .bundleNotFound(let path):
            return "アプリ本体が見つかりませんでした: \(path)"
        case .unexpectedSymlink(let path):
            return "シンボリックリンクが検出されたため安全のため中断しました: \(path)"
        case .notADirectory(let path):
            return "アプリバンドルが有効なディレクトリではありません: \(path)"
        case .removalFailed(let detail):
            return "ファイルの削除に失敗しました: \(detail)"
        }
    }
}

public protocol TyperetSystemUninstallBackend {
    var isRoot: Bool { get }
    func snapshotBundleProcesses(bundlePath: String) -> [TyperetProcessIdentity]
    func unregisterLaunchServices(bundlePath: String)
    func removeBundle(atPath path: String) throws
    func bundleExists(atPath path: String) -> Bool
    func isSymbolicLink(atPath path: String) -> Bool
    func isDirectory(atPath path: String) -> Bool
    /// Attempts to forget the package receipt and returns `true` when the
    /// receipt is confirmed absent (either forgotten or already missing).
    func forgetPackageReceipt(identifier: String) -> Bool
    func refreshTISInstalledSources()
}

public enum TyperetUninstallerCore {
    public static let bundleIdentifier = "app.typeret.inputmethod.typeret"
    public static let packageIdentifier = "app.typeret.inputmethod.typeret"
    public static let systemBundlePath = "/Library/Input Methods/TyperetInputMethod.app"
    public static let systemExecutablePath = "/Library/Input Methods/TyperetInputMethod.app/Contents/MacOS/TyperetInputMethod"
    public static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    public static let pkgutilPath = "/usr/sbin/pkgutil"
    public static let warningLinePrefix = "typeret uninstall-system: warning="
    public static let siblingLinePrefix = "typeret uninstall-system: sibling="

    /// Static AppleScript command invoking the hardcoded system binary with
    /// `--uninstall-system`. Never interpolates dynamic paths or user input.
    public static let privilegedUninstallAppleScript =
        "do shell script \"'/Library/Input Methods/TyperetInputMethod.app/Contents/MacOS/TyperetInputMethod' --uninstall-system\" with administrator privileges with prompt \"typeret をアンインストールするには管理者パスワードを入力してください。\""

    public static func resolveTarget(bundleURL: URL, homeDirectoryURL: URL) -> TyperetUninstallTarget {
        let normalizedBundleURL = bundleURL.standardizedFileURL
        let normalizedPath = normalizedBundleURL.path
        if normalizedPath == systemBundlePath {
            return .system(bundleURL: normalizedBundleURL)
        }
        let userLocalURL = userLocalBundleURL(homeDirectoryURL: homeDirectoryURL)
        if normalizedPath == userLocalURL.path {
            return .userLocal(bundleURL: normalizedBundleURL)
        }
        return .unsupported(bundleURL: normalizedBundleURL)
    }

    public static func userLocalBundleURL(homeDirectoryURL: URL) -> URL {
        homeDirectoryURL
            .standardizedFileURL
            .appendingPathComponent("Library/Input Methods/TyperetInputMethod.app", isDirectory: true)
            .standardizedFileURL
    }

    /// Returns the alternate install location that shares the same TIS IDs and
    /// user-level logs/preferences when both system and user-local bundles coexist.
    public static func alternateInstallURL(
        for target: TyperetUninstallTarget,
        homeDirectoryURL: URL
    ) -> URL? {
        switch target {
        case .system:
            return userLocalBundleURL(homeDirectoryURL: homeDirectoryURL)
        case .userLocal:
            return URL(fileURLWithPath: systemBundlePath, isDirectory: true)
        case .unsupported:
            return nil
        }
    }

    public static func userConfigDirectoryURL(homeDirectoryURL: URL) -> URL {
        homeDirectoryURL
            .standardizedFileURL
            .appendingPathComponent(".config/typeret", isDirectory: true)
    }

    /// Returns shared auxiliary paths (logs, preferences plist) to clean up
    /// when no alternate installation of typeret remains on the machine.
    public static func sharedAuxiliaryCleanupURLs(
        homeDirectoryURL: URL,
        preserveSharedState: Bool
    ) -> [URL] {
        guard !preserveSharedState else {
            return []
        }
        let home = homeDirectoryURL.standardizedFileURL
        return [
            home.appendingPathComponent("Library/Logs/typeret", isDirectory: true),
            home.appendingPathComponent("Library/Preferences/\(bundleIdentifier).plist", isDirectory: false),
        ]
    }

    public static func parseSystemUninstallWarnings(stdout: String) -> [String] {
        stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine in
                let line = String(rawLine)
                guard line.hasPrefix(warningLinePrefix) else {
                    return nil
                }
                let message = String(line.dropFirst(warningLinePrefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return message.isEmpty ? nil : message
            }
    }

    public static func parseSystemUninstallSiblings(stdout: String) -> [TyperetProcessIdentity] {
        stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine in
                let line = String(rawLine)
                guard line.hasPrefix(siblingLinePrefix) else {
                    return nil
                }
                let token = String(line.dropFirst(siblingLinePrefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return TyperetProcessIdentity.decode(token: token)
            }
    }

    /// Detects user cancellation of macOS `osascript` administrator auth prompts
    /// across all locales (macOS always reports AppleScript error `(-128)`).
    public static func isAdminCancellation(exitCode: Int32, stderr: String) -> Bool {
        exitCode != 0 && stderr.contains("(-128)")
    }

    public static func isSymbolicLink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func isDirectoryNotSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// Safely removes a file or directory if present, refusing to follow or delete
    /// symbolic links. Returns `true` if an item existed and was removed.
    @discardableResult
    public static func removeItemSafelyIfPresent(
        at url: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let path = url.standardizedFileURL.path
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT {
                return false
            }
            throw TyperetUninstallError.removalFailed(String(cString: strerror(errno)))
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw TyperetUninstallError.unexpectedSymlink(path)
        }
        do {
            try fileManager.removeItem(atPath: path)
        } catch {
            throw TyperetUninstallError.removalFailed(error.localizedDescription)
        }
        return true
    }

    /// Performs root-level uninstallation of the system-installed `.pkg` bundle.
    public static func runSystemUninstall(
        bundleURL: URL,
        backend: TyperetSystemUninstallBackend
    ) -> Result<TyperetSystemUninstallReport, TyperetUninstallError> {
        guard backend.isRoot else {
            return .failure(.requiresRoot)
        }
        let path = bundleURL.standardizedFileURL.path
        guard path == systemBundlePath else {
            return .failure(.unsupportedBundlePath(path))
        }
        guard !backend.isSymbolicLink(atPath: path) else {
            return .failure(.unexpectedSymlink(path))
        }
        guard backend.bundleExists(atPath: path) else {
            return .failure(.bundleNotFound(path))
        }
        guard backend.isDirectory(atPath: path) else {
            return .failure(.notADirectory(path))
        }

        // Capture bundle processes right before unlinking the bundle so even
        // siblings launched during the admin auth prompt are recorded while
        // `proc_pidpath` can still resolve the executable vnode.
        let siblingProcesses = backend.snapshotBundleProcesses(bundlePath: path)
        backend.unregisterLaunchServices(bundlePath: path)
        do {
            try backend.removeBundle(atPath: path)
        } catch let error as TyperetUninstallError {
            return .failure(error)
        } catch {
            return .failure(.removalFailed(error.localizedDescription))
        }
        if backend.bundleExists(atPath: path) {
            return .failure(.removalFailed("\(path) が削除後も残っています"))
        }

        var warnings: [String] = []
        if !backend.forgetPackageReceipt(identifier: packageIdentifier) {
            warnings.append("パッケージレシート (\(packageIdentifier)) を削除できませんでした")
        }
        backend.refreshTISInstalledSources()
        return .success(
            TyperetSystemUninstallReport(
                removedPath: path,
                warnings: warnings,
                siblingProcesses: siblingProcesses
            )
        )
    }
}
