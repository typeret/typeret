import Foundation
import TyperetInputMethodCore

final class TyperetLogger: @unchecked Sendable {
    static let shared = TyperetLogger()

    #if DEBUG || TYPERET_DEV_BUILD
    static let persistsLogsToDisk = true
    #else
    static let persistsLogsToDisk = false
    #endif

    private let sessionID = UUID().uuidString
    private let eventLogger: TyperetEventLogger
    private let debugStateLock = NSLock()
    private var _logScreenTerms: Bool = false
    private let envLogScreenTerms: Bool

    private init() {
        let settings = TyperetLoggingSettings()
        #if DEBUG || TYPERET_DEV_BUILD
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/typeret", isDirectory: true)
        self.eventLogger = TyperetEventLogger(
            destination: .file(directory.appendingPathComponent("events.jsonl")),
            settings: settings
        )
        let envValue = ProcessInfo.processInfo.environment["TYPERET_LOG_SCREEN_TERMS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.envLogScreenTerms = (envValue == "1" || envValue == "true" || envValue == "yes")
        #else
        self.eventLogger = TyperetEventLogger(
            destination: .inMemory(),
            settings: settings
        )
        self.envLogScreenTerms = false
        #endif
    }

    /// Explicit debug opt-in for logging plaintext `screen_terms` arrays to events.jsonl
    /// in development builds. Always false when file logging is disabled.
    var logScreenTerms: Bool {
        get {
            guard Self.persistsLogsToDisk else {
                return false
            }
            if envLogScreenTerms {
                return true
            }
            debugStateLock.lock()
            defer { debugStateLock.unlock() }
            return _logScreenTerms
        }
        set {
            guard Self.persistsLogsToDisk else {
                return
            }
            debugStateLock.lock()
            _logScreenTerms = newValue
            debugStateLock.unlock()
        }
    }

    func info(
        event: String,
        component: String,
        compositionID: String? = nil,
        requestID: Int? = nil,
        client: TyperetEditingContextClientSource? = nil,
        data: [String: Any] = [:]
    ) {
        log(
            level: .info,
            event: event,
            component: component,
            compositionID: compositionID,
            requestID: requestID,
            client: client,
            data: data
        )
    }

    func debug(
        event: String,
        component: String,
        compositionID: String? = nil,
        requestID: Int? = nil,
        client: TyperetEditingContextClientSource? = nil,
        data: [String: Any] = [:]
    ) {
        log(
            level: .debug,
            event: event,
            component: component,
            compositionID: compositionID,
            requestID: requestID,
            client: client,
            data: data
        )
    }

    func error(
        event: String,
        component: String,
        compositionID: String? = nil,
        requestID: Int? = nil,
        client: TyperetEditingContextClientSource? = nil,
        data: [String: Any] = [:]
    ) {
        log(
            level: .error,
            event: event,
            component: component,
            compositionID: compositionID,
            requestID: requestID,
            client: client,
            data: data
        )
    }

    func textPreview(_ text: String) -> [String: Any] {
        TyperetLogTextPreview.make(
            text,
            limit: eventLogger.currentSettings().previewCharacters
        ).jsonObject
    }

    func conversionTextPreview(_ text: String) -> [String: Any] {
        TyperetLogTextPreview.make(
            text,
            limit: eventLogger.currentSettings().conversionPreviewCharacters
        ).jsonObject
    }

    func appContextData(_ context: TyperetAppContext) -> [String: Any] {
        var data: [String: Any] = [:]
        if let windowTitle = context.windowTitle {
            data["window"] = textPreview(windowTitle)
        }
        if let focusedRole = context.focusedRole {
            data["focused_role"] = textPreview(focusedRole)
        }
        if let focusedSubrole = context.focusedSubrole {
            data["focused_subrole"] = textPreview(focusedSubrole)
        }
        if let placeholder = context.placeholder {
            data["placeholder"] = textPreview(placeholder)
        }
        if let description = context.description {
            data["description"] = textPreview(description)
        }
        if let document = context.document {
            data["document"] = textPreview(document)
        }
        return data
    }

    func appContextMissingFields(_ context: TyperetAppContext) -> [String] {
        var missing: [String] = []
        if context.windowTitle == nil {
            missing.append("window")
        }
        if context.focusedRole == nil {
            missing.append("focused_role")
        }
        if context.focusedSubrole == nil {
            missing.append("focused_subrole")
        }
        if context.placeholder == nil {
            missing.append("placeholder")
        }
        if context.description == nil {
            missing.append("description")
        }
        if context.document == nil {
            missing.append("document")
        }
        return missing
    }

    func editingContextData(_ context: TyperetEditingContext?) -> [String: Any] {
        guard let context else {
            return ["available": false]
        }
        var before = textPreview(context.before)
        before["truncated_by_source"] = context.beforeTruncated
        var selected = textPreview(context.selected)
        selected["truncated_by_source"] = context.selectedTruncated
        var after = textPreview(context.after)
        after["truncated_by_source"] = context.afterTruncated
        var data: [String: Any] = [
            "available": true,
            "app_name": context.appName.map { textPreview($0) } ?? NSNull(),
            "app_context": appContextData(context.appContext),
            "has_cursor_context": context.hasCursorContext,
            "before": before,
            "selected": selected,
            "after": after,
            "screen_terms_count": context.screenTerms.count
        ]
        if logScreenTerms {
            data["screen_terms"] = context.screenTerms
        }
        return data
    }

    func sourceData(_ source: TyperetEditingContextClientSource) -> [String: Any] {
        var data: [String: Any] = [
            "bundle_id": source.bundleIdentifier
        ]
        if let appName = source.appName {
            data["app_name"] = appName
        }
        if let processIdentifier = source.processIdentifier {
            data["pid"] = Int(processIdentifier)
        }
        return data
    }

    private func log(
        level: TyperetLogLevel,
        event: String,
        component: String,
        compositionID: String?,
        requestID: Int?,
        client: TyperetEditingContextClientSource?,
        data: [String: Any]
    ) {
        eventLogger.log(
            level: level,
            event: event,
            component: component,
            sessionID: sessionID,
            compositionID: compositionID,
            requestID: requestID,
            client: client.map { sourceData($0) },
            data: data
        )
    }
}
