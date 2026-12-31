import Foundation

public enum TyperetInputSourceCLICommand: Equatable, Sendable {
    case register(TyperetInputSourceRegistrationOptions)
    case checkEnabled
    case refreshSystemCache
    case uninstallSystem

    /// Parses process arguments for the built-in headless CLI modes.
    /// Returns `nil` when normal IMK server startup should proceed.
    public static func parse(arguments: [String]) -> TyperetInputSourceCLICommand? {
        let args = Array(arguments.dropFirst())
        if args.contains("--uninstall-system") {
            return .uninstallSystem
        }
        if args.contains("--refresh-system-input-sources") {
            return .refreshSystemCache
        }
        if args.contains("--check-input-source-enabled") {
            return .checkEnabled
        }
        if args.contains("--register-input-source") {
            return .register(
                TyperetInputSourceRegistrationOptions(
                    reactivate: args.contains("--reactivate-input-source")
                )
            )
        }
        return nil
    }
}

public struct TyperetInputSourceRegistrationOptions: Equatable, Sendable {
    public var reactivate: Bool
    /// When `true` (used on macOS 27+ during non-interactive `postinstall`),
    /// registers the bundle and disables stray Roman mode without invoking
    /// `TISEnableInputSource`, avoiding a premature modal System Settings sheet
    /// over `Installer.app` before `TyperetSetup.app` guides the user.
    public var skipInteractiveEnable: Bool

    public init(reactivate: Bool = false, skipInteractiveEnable: Bool = false) {
        self.reactivate = reactivate
        self.skipInteractiveEnable = skipInteractiveEnable
    }

    /// Parses process arguments for the built-in `--register-input-source` CLI mode.
    /// Returns `nil` when normal IMK server startup should proceed.
    public static func parse(arguments: [String]) -> TyperetInputSourceRegistrationOptions? {
        guard case let .register(options) = TyperetInputSourceCLICommand.parse(arguments: arguments) else {
            return nil
        }
        return options
    }
}

public enum TyperetInputSourceRegistrationOutcome: String, Equatable, Sendable {
    case alreadyEnabled = "already_enabled"
    case enabled = "enabled"
    case reactivated = "reactivated"
    case registeredPendingConsent = "registered_pending_consent"
    case missingInstalledSource = "missing_installed_source"
    case enableFailed = "enable_failed"
    case notEnabledAfterEnable = "not_enabled_after_enable"

    public var isSuccess: Bool {
        switch self {
        case .alreadyEnabled, .enabled, .reactivated, .registeredPendingConsent:
            return true
        case .missingInstalledSource, .enableFailed, .notEnabledAfterEnable:
            return false
        }
    }
}

public struct TyperetInputSourceRegistrationReport: Equatable, Sendable {
    public var outcome: TyperetInputSourceRegistrationOutcome
    public var registerStatus: Int32?
    public var parentEnableStatus: Int32?
    public var enableStatus: Int32?
    public var disableStatus: Int32?
    public var romanDisabled: Bool
    public var japaneseEnabledAfter: Bool

    public init(
        outcome: TyperetInputSourceRegistrationOutcome,
        registerStatus: Int32? = nil,
        parentEnableStatus: Int32? = nil,
        enableStatus: Int32? = nil,
        disableStatus: Int32? = nil,
        romanDisabled: Bool = false,
        japaneseEnabledAfter: Bool = false
    ) {
        self.outcome = outcome
        self.registerStatus = registerStatus
        self.parentEnableStatus = parentEnableStatus
        self.enableStatus = enableStatus
        self.disableStatus = disableStatus
        self.romanDisabled = romanDisabled
        self.japaneseEnabledAfter = japaneseEnabledAfter
    }

    public var logLine: String {
        var parts = [
            "typeret register: outcome=\(outcome.rawValue)",
            "enabled=\(japaneseEnabledAfter)",
            "roman_disabled=\(romanDisabled)",
        ]
        if let registerStatus {
            parts.append("register_status=\(registerStatus)")
        }
        if let parentEnableStatus {
            parts.append("parent_enable_status=\(parentEnableStatus)")
        }
        if let disableStatus {
            parts.append("disable_status=\(disableStatus)")
        }
        if let enableStatus {
            parts.append("enable_status=\(enableStatus)")
        }
        return parts.joined(separator: " ")
    }
}

public struct TyperetInputSourceCheckReport: Equatable, Sendable {
    public var japaneseEnabled: Bool
    public var romanEnabled: Bool

    public init(japaneseEnabled: Bool, romanEnabled: Bool) {
        self.japaneseEnabled = japaneseEnabled
        self.romanEnabled = romanEnabled
    }

    public var isSatisfied: Bool {
        japaneseEnabled && !romanEnabled
    }

    public var logLine: String {
        "typeret register-check: japanese_enabled=\(japaneseEnabled) roman_enabled=\(romanEnabled)"
    }
}

public struct TyperetSystemCacheRefreshReport: Equatable, Sendable {
    public var registerStatus: Int32
    public var japaneseDiscovered: Bool

    public init(registerStatus: Int32, japaneseDiscovered: Bool) {
        self.registerStatus = registerStatus
        self.japaneseDiscovered = japaneseDiscovered
    }

    public var logLine: String {
        "typeret system-cache-refresh: register_status=\(registerStatus) japanese_discovered=\(japaneseDiscovered)"
    }
}

public protocol TyperetTISRegistrationBackend {
    func isSourceEnabled(id: String) -> Bool
    func isSourceInstalled(id: String) -> Bool
    func registerInputSource(bundleURL: URL) -> Int32
    func enableInputSource(id: String) -> Int32?
    func disableInputSource(id: String) -> Int32?
    func sleep(milliseconds: Int)
}

public enum TyperetInputSourceRegistrarCore {
    public static let bundleID = "app.typeret.inputmethod.typeret"
    public static let japaneseInputSourceID = "app.typeret.inputmethod.typeret.Japanese"
    public static let romanInputSourceID = "app.typeret.inputmethod.typeret.Roman"

    /// Registers the bundle and enumerates installed sources so macOS updates
    /// `/System/Library/Caches/com.apple.IntlDataCache.le(.kbdx)` when run as
    /// root during package postinstall, making `typeret` appear immediately in
    /// System Settings → Keyboard → Input Sources without requiring logout.
    public static func refreshSystemCache(
        bundleURL: URL,
        backend: TyperetTISRegistrationBackend,
        discoveryAttempts: Int = 10,
        discoveryIntervalMs: Int = 100
    ) -> TyperetSystemCacheRefreshReport {
        let registerStatus = backend.registerInputSource(bundleURL: bundleURL)
        var discovered = false
        let maxAttempts = max(1, discoveryAttempts)
        for attempt in 0..<maxAttempts {
            if backend.isSourceInstalled(id: japaneseInputSourceID) {
                discovered = true
                break
            }
            if attempt + 1 < maxAttempts {
                backend.sleep(milliseconds: discoveryIntervalMs)
            }
        }
        return TyperetSystemCacheRefreshReport(
            registerStatus: registerStatus,
            japaneseDiscovered: discovered
        )
    }

    /// Checks enabled status using only enabled-source queries (never calling
    /// `includeAllInstalled: true`) so macOS's in-process TIS cache cannot cause
    /// false positives. Callers should run this in a fresh process after
    /// `--register-input-source` to confirm OS-level persistence.
    public static func checkEnabled(
        backend: TyperetTISRegistrationBackend
    ) -> TyperetInputSourceCheckReport {
        TyperetInputSourceCheckReport(
            japaneseEnabled: backend.isSourceEnabled(id: japaneseInputSourceID),
            romanEnabled: backend.isSourceEnabled(id: romanInputSourceID)
        )
    }

    /// Triggers interactive one-click enablement of `typeret Japanese` ONLY
    /// (never enabling the parent bundle directly or Roman mode). On macOS 27+,
    /// calling `TISEnableInputSource` for `japaneseInputSourceID` directly
    /// opens the native System Settings consent sheet for `typeret Japanese`.
    @discardableResult
    public static func requestInteractiveJapaneseEnable(
        bundleURL: URL,
        backend: TyperetTISRegistrationBackend
    ) -> Int32? {
        if !backend.isSourceInstalled(id: japaneseInputSourceID) {
            _ = backend.registerInputSource(bundleURL: bundleURL)
        }
        return backend.enableInputSource(id: japaneseInputSourceID)
    }

    /// Registers and attempts to enable `typeret Japanese` while keeping the
    /// compatibility `Roman` mode disabled. Queries enabled state before
    /// installed state to avoid macOS's in-process TIS mode cache reporting
    /// disabled modes as enabled.
    public static func run(
        bundleURL: URL,
        options: TyperetInputSourceRegistrationOptions,
        backend: TyperetTISRegistrationBackend,
        discoveryAttempts: Int = 30,
        discoveryIntervalMs: Int = 100,
        verifyAttempts: Int = 10,
        verifyIntervalMs: Int = 100,
        reactivatePauseMs: Int = 200
    ) -> TyperetInputSourceRegistrationReport {
        let initiallyEnabledJapanese = backend.isSourceEnabled(id: japaneseInputSourceID)
        var romanDisabled = disableRomanIfEnabled(backend: backend)

        // Upgrade path: leave an already-enabled Japanese input source untouched
        // so the user's active selection and settings are never disturbed.
        if !options.reactivate, initiallyEnabledJapanese {
            return TyperetInputSourceRegistrationReport(
                outcome: .alreadyEnabled,
                romanDisabled: romanDisabled,
                japaneseEnabledAfter: true
            )
        }

        let registerStatus = backend.registerInputSource(bundleURL: bundleURL)

        var foundInstalled = false
        let maxDiscovery = max(1, discoveryAttempts)
        for attempt in 0..<maxDiscovery {
            if backend.isSourceInstalled(id: japaneseInputSourceID) {
                foundInstalled = true
                break
            }
            if attempt + 1 < maxDiscovery {
                backend.sleep(milliseconds: discoveryIntervalMs)
            }
        }
        guard foundInstalled else {
            return TyperetInputSourceRegistrationReport(
                outcome: .missingInstalledSource,
                registerStatus: registerStatus,
                romanDisabled: romanDisabled,
                japaneseEnabledAfter: false
            )
        }

        if options.skipInteractiveEnable {
            return TyperetInputSourceRegistrationReport(
                outcome: .registeredPendingConsent,
                registerStatus: registerStatus,
                romanDisabled: romanDisabled,
                japaneseEnabledAfter: initiallyEnabledJapanese
            )
        }

        var disableStatus: Int32?
        if options.reactivate, initiallyEnabledJapanese {
            disableStatus = backend.disableInputSource(id: japaneseInputSourceID)
            if reactivatePauseMs > 0 {
                backend.sleep(milliseconds: reactivatePauseMs)
            }
        }

        // Enable the parent Keyboard Input Method source before enabling the
        // Japanese mode so older and newer macOS TIS stacks register both.
        let parentEnableStatus = backend.enableInputSource(id: bundleID)
        let enableStatus = backend.enableInputSource(id: japaneseInputSourceID)

        // Enabling the parent IME on macOS can automatically enable the
        // compatibility Roman mode because its Info.plist keeps default state
        // true for IMK/Chrome stability. Always disable Roman right after enable.
        if disableRomanIfEnabled(backend: backend) {
            romanDisabled = true
        }

        guard let enableStatus, enableStatus == 0 else {
            return TyperetInputSourceRegistrationReport(
                outcome: .enableFailed,
                registerStatus: registerStatus,
                parentEnableStatus: parentEnableStatus,
                enableStatus: enableStatus,
                disableStatus: disableStatus,
                romanDisabled: romanDisabled,
                japaneseEnabledAfter: backend.isSourceEnabled(id: japaneseInputSourceID)
            )
        }

        var enabledAfter = false
        let maxVerify = max(1, verifyAttempts)
        for attempt in 0..<maxVerify {
            if backend.isSourceEnabled(id: japaneseInputSourceID) {
                enabledAfter = true
                break
            }
            if attempt + 1 < maxVerify {
                backend.sleep(milliseconds: verifyIntervalMs)
            }
        }

        if disableRomanIfEnabled(backend: backend) {
            romanDisabled = true
        }

        guard enabledAfter else {
            return TyperetInputSourceRegistrationReport(
                outcome: .notEnabledAfterEnable,
                registerStatus: registerStatus,
                parentEnableStatus: parentEnableStatus,
                enableStatus: enableStatus,
                disableStatus: disableStatus,
                romanDisabled: romanDisabled,
                japaneseEnabledAfter: false
            )
        }

        let outcome: TyperetInputSourceRegistrationOutcome =
            (options.reactivate && initiallyEnabledJapanese) ? .reactivated : .enabled
        return TyperetInputSourceRegistrationReport(
            outcome: outcome,
            registerStatus: registerStatus,
            parentEnableStatus: parentEnableStatus,
            enableStatus: enableStatus,
            disableStatus: disableStatus,
            romanDisabled: romanDisabled,
            japaneseEnabledAfter: true
        )
    }

    @discardableResult
    private static func disableRomanIfEnabled(backend: TyperetTISRegistrationBackend) -> Bool {
        guard backend.isSourceEnabled(id: romanInputSourceID) else {
            return false
        }
        return backend.disableInputSource(id: romanInputSourceID) == 0
    }
}
