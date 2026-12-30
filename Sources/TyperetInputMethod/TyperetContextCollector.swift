import AppKit
import Foundation
import InputMethodKit
import TyperetInputMethodCore

@MainActor
final class TyperetContextCollector {
    private let reader: TyperetEditingContextReader
    private let screenContextProvider = TyperetScreenContextProvider()
    private let cache = TyperetEditingContextCache()
    private let refreshQueue = DispatchQueue(label: "typeret.inputmethod.context-collector", qos: .utility)
    private var activeSource: TyperetEditingContextClientSource?
    private var inFlightKeys = Set<TyperetEditingContextClientCacheKey>()
    private var debounceWorkItem: DispatchWorkItem?
    private var workspaceObserver: NSObjectProtocol?
    private var isEnabled = true
    private var isScreenTermsEnabled = false

    init(reader: TyperetEditingContextReader) {
        self.reader = reader
        self.workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshActiveIfNeeded(reason: "workspace_activate", force: true)
            }
        }
        // Pre-warm the Terms lexicon off the main thread so the first extraction is ~1-2ms.
        refreshQueue.async {
            _ = TyperetScreenTermsLexiconStore.shared.current()
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            inFlightKeys.removeAll()
            cache.clear()
        }
    }

    func setScreenTermsEnabled(_ enabled: Bool) {
        let changed = (isScreenTermsEnabled != enabled)
        isScreenTermsEnabled = enabled
        guard changed else {
            return
        }
        if !enabled {
            cache.clearScreenTerms()
        } else {
            cache.invalidateScreenTerms()
            if isEnabled, let activeSource {
                requestRefresh(source: activeSource, reason: "screen_terms_enabled", force: true)
            }
        }
    }

    func activate(client: Any!) {
        guard isEnabled else {
            return
        }
        guard let inputClient = client as? IMKTextInput else {
            return
        }
        let source = reader.source(from: inputClient)
        activeSource = source
        requestRefresh(source: source, reason: "activate", force: true)
    }

    func deactivate() {
        activeSource = nil
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
    }

    func noteRawBufferTransition(client: Any!, previousRawBuffer: String, currentRawBuffer: String) {
        guard isEnabled else {
            return
        }
        guard let inputClient = client as? IMKTextInput else {
            return
        }
        let source = reader.source(from: inputClient)
        activeSource = source
        if previousRawBuffer.isEmpty, !currentRawBuffer.isEmpty {
            requestRefresh(source: source, reason: "raw_begin")
        }
        if !currentRawBuffer.isEmpty {
            scheduleDebouncedRefresh(source: source)
        }
    }

    func cachedMetadata(for client: IMKTextInput) -> TyperetContextCacheLookup {
        let source = reader.source(from: client)
        activeSource = source
        guard isEnabled else {
            return TyperetContextCacheLookup(
                source: source,
                metadata: nil,
                negativeHit: false,
                lookupMilliseconds: "0.000"
            )
        }
        let lookup = cache.lookup(source: source)
        TyperetLogger.shared.debug(
            event: "context.cache_lookup",
            component: "context",
            client: source,
            data: [
                "lookup_ms": lookup.lookupMilliseconds,
                "hit": lookup.metadata != nil,
                "negative_hit": lookup.negativeHit
            ]
        )
        if lookup.metadata == nil, !lookup.negativeHit {
            requestRefresh(source: source, reason: "lookup_miss")
        } else if cache.shouldRefresh(source: source) {
            requestRefresh(source: source, reason: "terms_expired")
        }
        return lookup
    }

    private func refreshActiveIfNeeded(reason: String, force: Bool = false) {
        guard isEnabled else {
            return
        }
        guard let activeSource else {
            return
        }
        requestRefresh(source: activeSource, reason: reason, force: force)
    }

    private func scheduleDebouncedRefresh(source: TyperetEditingContextClientSource) {
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.requestRefresh(source: source, reason: "input_debounce")
            }
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: workItem)
    }

    private func requestRefresh(
        source: TyperetEditingContextClientSource,
        reason: String,
        force: Bool = false
    ) {
        guard isEnabled else {
            return
        }
        guard force || cache.shouldRefresh(source: source) else {
            return
        }
        let key = TyperetEditingContextClientCacheKey(source: source)
        guard inFlightKeys.insert(key).inserted else {
            return
        }

        let reader = self.reader
        let screenContextProvider = self.screenContextProvider
        let collectScreenTerms = self.isScreenTermsEnabled
        let startedAt = DispatchTime.now().uptimeNanoseconds
        refreshQueue.async { [weak self] in
            if TyperetScreenContextProvider.isSensitiveApp(bundleIdentifier: source.bundleIdentifier) {
                let secureMetadata = TyperetAccessibilityMetadata(
                    isSecure: true,
                    appContext: TyperetAppContext(),
                    screenTerms: []
                )
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.completeRefresh(
                            source: source,
                            metadata: secureMetadata,
                            screenSnapshot: nil,
                            reason: reason,
                            startedAt: startedAt
                        )
                    }
                }
                return
            }
            guard var metadata = reader.readAppMetadata(source: source) else {
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.completeRefresh(
                            source: source,
                            metadata: nil,
                            screenSnapshot: nil,
                            reason: reason,
                            startedAt: startedAt
                        )
                    }
                }
                return
            }
            var screenSnapshot: TyperetScreenContextSnapshot?
            if !metadata.isSecure && collectScreenTerms {
                let snapshot = screenContextProvider.collectSnapshot(
                    source: source,
                    windowTitle: metadata.appContext.windowTitle
                )
                if snapshot.isSecure {
                    metadata = TyperetAccessibilityMetadata(isSecure: true, appContext: TyperetAppContext(), screenTerms: [])
                } else {
                    metadata.screenTerms = snapshot.terms
                }
                screenSnapshot = snapshot
            }
            let finalMetadata = metadata
            let finalSnapshot = screenSnapshot
            DispatchQueue.main.async { [weak self] in
                Task { @MainActor [weak self] in
                    self?.completeRefresh(
                        source: source,
                        metadata: finalMetadata,
                        screenSnapshot: finalSnapshot,
                        reason: reason,
                        startedAt: startedAt
                    )
                }
            }
        }
    }

    private func completeRefresh(
        source: TyperetEditingContextClientSource,
        metadata: TyperetAccessibilityMetadata?,
        screenSnapshot: TyperetScreenContextSnapshot?,
        reason: String,
        startedAt: UInt64
    ) {
        guard isEnabled else {
            return
        }
        inFlightKeys.remove(TyperetEditingContextClientCacheKey(source: source))
        let refreshMs = Self.elapsedMilliseconds(since: startedAt)
        guard var metadata else {
            cache.storeFailure(source: source)
            TyperetLogger.shared.info(
                event: "context.cache_refreshed",
                component: "context",
                client: source,
                data: [
                    "refresh_ms": refreshMs,
                    "result": "failure",
                    "reason": reason
                ]
            )
            return
        }
        if !isScreenTermsEnabled {
            metadata.screenTerms = []
        }
        let effectiveSnapshot = isScreenTermsEnabled ? screenSnapshot : nil
        cache.store(metadata: metadata, hasScreenSnapshot: effectiveSnapshot != nil, source: source)
        var data: [String: Any] = [
            "refresh_ms": refreshMs,
            "result": "stored",
            "reason": reason,
            "secure": metadata.isSecure,
            "app_context_empty": metadata.appContext.isEmpty,
            "missing_fields": TyperetLogger.shared.appContextMissingFields(metadata.appContext),
            "app_context": TyperetLogger.shared.appContextData(metadata.appContext),
            "screen_terms_count": metadata.screenTerms.count
        ]
        if TyperetLogger.shared.logScreenTerms {
            data["screen_terms"] = metadata.screenTerms
        }
        if let effectiveSnapshot {
            data["screen_terms_strategy"] = effectiveSnapshot.strategy
            data["screen_terms_ax_ms"] = String(format: "%.2f", effectiveSnapshot.axElapsedMs)
            data["screen_terms_extract_ms"] = String(format: "%.2f", effectiveSnapshot.extractElapsedMs)
            data["screen_terms_ax_blocks"] = effectiveSnapshot.axBlockCount
            data["screen_terms_ax_nodes"] = effectiveSnapshot.axNodesVisited
            data["screen_terms_truncated"] = effectiveSnapshot.truncatedByBudget
        }
        TyperetLogger.shared.info(
            event: "context.cache_refreshed",
            component: "context",
            client: source,
            data: data
        )
    }

    private static func elapsedMilliseconds(since start: UInt64) -> String {
        let nanoseconds = DispatchTime.now().uptimeNanoseconds - start
        return String(format: "%.3f", Double(nanoseconds) / 1_000_000)
    }
}

private extension TyperetEditingContextClientCacheKey {
    init(source: TyperetEditingContextClientSource) {
        self.init(
            bundleIdentifier: source.bundleIdentifier,
            processIdentifier: source.processIdentifier
        )
    }
}

struct TyperetContextCacheLookup {
    var source: TyperetEditingContextClientSource
    var metadata: TyperetAccessibilityMetadata?
    var negativeHit: Bool
    var lookupMilliseconds: String
}

@MainActor
private final class TyperetEditingContextCache {
    private struct Entry {
        var metadata: TyperetAccessibilityMetadata?
        var capturedAt: Date
        var failureUntil: Date?
        var screenTermsCapturedAt: Date?
    }

    private var entries: [TyperetEditingContextClientCacheKey: Entry] = [:]
    private let metadataTTL: TimeInterval = 30
    private let screenTermsTTL: TimeInterval = 12
    private let negativeTTL: TimeInterval = 20

    func clear() {
        entries.removeAll()
    }

    func clearScreenTerms() {
        for key in entries.keys {
            if var entry = entries[key] {
                entry.metadata?.screenTerms = []
                entry.screenTermsCapturedAt = nil
                entries[key] = entry
            }
        }
    }

    func invalidateScreenTerms() {
        for key in entries.keys {
            if var entry = entries[key] {
                entry.screenTermsCapturedAt = .distantPast
                entries[key] = entry
            }
        }
    }

    func lookup(source: TyperetEditingContextClientSource, now: Date = Date()) -> TyperetContextCacheLookup {
        let start = DispatchTime.now().uptimeNanoseconds
        let entry = entries[TyperetEditingContextClientCacheKey(source: source)]
        let metadata: TyperetAccessibilityMetadata?
        let negativeHit: Bool
        if let entry,
           let failureUntil = entry.failureUntil,
           failureUntil > now {
            metadata = nil
            negativeHit = true
        } else if let entry,
                  var cachedMetadata = entry.metadata,
                  now.timeIntervalSince(entry.capturedAt) <= metadataTTL {
            if let termsAt = entry.screenTermsCapturedAt,
               now.timeIntervalSince(termsAt) > screenTermsTTL {
                // Expire screenTerms on lookup so stale cross-tab/cross-window terms
                // cannot be locked into prewarm while appContext remains valid.
                cachedMetadata.screenTerms = []
            }
            metadata = cachedMetadata
            negativeHit = false
        } else {
            metadata = nil
            negativeHit = false
        }
        return TyperetContextCacheLookup(
            source: source,
            metadata: metadata,
            negativeHit: negativeHit,
            lookupMilliseconds: Self.elapsedMilliseconds(since: start)
        )
    }

    func shouldRefresh(source: TyperetEditingContextClientSource, now: Date = Date()) -> Bool {
        guard let entry = entries[TyperetEditingContextClientCacheKey(source: source)] else {
            return true
        }
        if let failureUntil = entry.failureUntil, failureUntil > now {
            return false
        }
        if let metadata = entry.metadata, now.timeIntervalSince(entry.capturedAt) <= metadataTTL {
            if !metadata.isSecure,
               let termsAt = entry.screenTermsCapturedAt,
               now.timeIntervalSince(termsAt) > screenTermsTTL {
                return true
            }
            return false
        }
        return true
    }

    func store(
        metadata: TyperetAccessibilityMetadata,
        hasScreenSnapshot: Bool,
        source: TyperetEditingContextClientSource,
        now: Date = Date()
    ) {
        entries[TyperetEditingContextClientCacheKey(source: source)] = Entry(
            metadata: metadata,
            capturedAt: now,
            failureUntil: nil,
            screenTermsCapturedAt: hasScreenSnapshot ? now : nil
        )
    }

    func storeFailure(source: TyperetEditingContextClientSource, now: Date = Date()) {
        entries[TyperetEditingContextClientCacheKey(source: source)] = Entry(
            metadata: nil,
            capturedAt: now,
            failureUntil: now.addingTimeInterval(negativeTTL),
            screenTermsCapturedAt: nil
        )
    }

    private static func elapsedMilliseconds(since start: UInt64) -> String {
        let nanoseconds = DispatchTime.now().uptimeNanoseconds - start
        return String(format: "%.3f", Double(nanoseconds) / 1_000_000)
    }
}
