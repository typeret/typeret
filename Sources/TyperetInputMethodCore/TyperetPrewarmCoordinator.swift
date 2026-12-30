import Foundation

public struct TyperetPrewarmTrigger: Equatable, Sendable {
    public var fingerprint: String
    public var force: Bool

    public init(fingerprint: String, force: Bool = false) {
        self.fingerprint = fingerprint
        self.force = force
    }
}

/// Pure state machine gating typing-time Cloud 31B prewarm requests.
///
/// Level-A context prewarm fires at most once per composition, deduplicating
/// identical editing contexts within `contextDedupeTTL`.
/// After `idleWakeupInterval` of server inactivity (or on first activity), fires on the
/// first character with `force: true` even when editing context is empty or within TTL,
/// waking up both the remote GPU and keep-alive transport before Enter.
public struct TyperetPrewarmCoordinator: Equatable, Sendable {
    public var minRawLength: Int
    public var contextDedupeTTL: TimeInterval
    public var idleWakeupInterval: TimeInterval
    public var unsupportedBackoff: TimeInterval

    private var attemptedCompositionID: String?
    private var lastWarmedFingerprint: String?
    private var lastWarmedAt: Date?
    private var lastServerActivityAt: Date?
    private var unsupportedUntil: Date?

    public init(
        minRawLength: Int = 3,
        contextDedupeTTL: TimeInterval = 30,
        idleWakeupInterval: TimeInterval = 15,
        unsupportedBackoff: TimeInterval = 60
    ) {
        self.minRawLength = max(1, minRawLength)
        self.contextDedupeTTL = max(0, contextDedupeTTL)
        self.idleWakeupInterval = max(0, idleWakeupInterval)
        self.unsupportedBackoff = max(0, unsupportedBackoff)
    }

    public func isIdleWakeup(now: Date = Date()) -> Bool {
        guard idleWakeupInterval > 0 else {
            return false
        }
        guard let lastServerActivityAt else {
            return true
        }
        return now.timeIntervalSince(lastServerActivityAt) >= idleWakeupInterval
    }

    public mutating func shouldTrigger(
        compositionID: String,
        rawInput: String,
        editingContext: TyperetEditingContext?,
        now: Date = Date()
    ) -> TyperetPrewarmTrigger? {
        guard !compositionID.isEmpty else {
            return nil
        }
        if let unsupportedUntil, unsupportedUntil > now {
            return nil
        }
        guard attemptedCompositionID != compositionID else {
            return nil
        }
        let contextFingerprint = editingContext.flatMap(Self.contextFingerprint(for:)) ?? ""
        let idleWakeup = isIdleWakeup(now: now)
        if idleWakeup {
            guard !rawInput.isEmpty else {
                return nil
            }
            attemptedCompositionID = compositionID
            return TyperetPrewarmTrigger(fingerprint: contextFingerprint, force: true)
        }
        guard rawInput.count >= minRawLength,
              !contextFingerprint.isEmpty
        else {
            return nil
        }
        if let lastWarmedFingerprint,
           let lastWarmedAt,
           lastWarmedFingerprint == contextFingerprint,
           now.timeIntervalSince(lastWarmedAt) <= contextDedupeTTL {
            attemptedCompositionID = compositionID
            return nil
        }
        attemptedCompositionID = compositionID
        return TyperetPrewarmTrigger(fingerprint: contextFingerprint, force: false)
    }

    public mutating func recordServerActivity(now: Date = Date()) {
        lastServerActivityAt = now
    }

    public mutating func recordSuccess(fingerprint: String, now: Date = Date()) {
        if !fingerprint.isEmpty {
            lastWarmedFingerprint = fingerprint
            lastWarmedAt = now
        }
        lastServerActivityAt = now
        unsupportedUntil = nil
    }

    public mutating func recordUnsupported(now: Date = Date()) {
        unsupportedUntil = now.addingTimeInterval(unsupportedBackoff)
    }

    public mutating func clearComposition(_ compositionID: String? = nil) {
        if compositionID == nil || attemptedCompositionID == compositionID {
            attemptedCompositionID = nil
        }
    }

    public mutating func reset() {
        attemptedCompositionID = nil
        lastWarmedFingerprint = nil
        lastWarmedAt = nil
        lastServerActivityAt = nil
        unsupportedUntil = nil
    }

    public static func contextFingerprint(for editingContext: TyperetEditingContext) -> String? {
        guard let object = editingContext.ftServerJSONObject(),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return text
    }
}
