import Foundation

public struct TyperetPostCommitCorrectionEvent: Equatable, Sendable {
    public var prevCompositionID: String?
    public var newCompositionID: String?
    public var elapsedMs: Int
    public var firstDeleteMs: Int
    public var deletedChars: Int
    public var prevCommittedLen: Int
    public var newCommittedLen: Int
    public var newCommitReason: String
    public var sameRaw: Bool
    public var kanaDistance: Int
    public var kanaOverlapRatio: Double
    public var surfaceChanged: Bool
    public var likelyForcedCorrection: Bool
    public var prevRaw: String
    public var prevCommittedText: String
    public var newRaw: String
    public var newCommittedText: String

    public init(
        prevCompositionID: String?,
        newCompositionID: String?,
        elapsedMs: Int,
        firstDeleteMs: Int,
        deletedChars: Int,
        prevCommittedLen: Int,
        newCommittedLen: Int,
        newCommitReason: String,
        sameRaw: Bool,
        kanaDistance: Int,
        kanaOverlapRatio: Double,
        surfaceChanged: Bool,
        likelyForcedCorrection: Bool,
        prevRaw: String,
        prevCommittedText: String,
        newRaw: String,
        newCommittedText: String
    ) {
        self.prevCompositionID = prevCompositionID
        self.newCompositionID = newCompositionID
        self.elapsedMs = elapsedMs
        self.firstDeleteMs = firstDeleteMs
        self.deletedChars = deletedChars
        self.prevCommittedLen = prevCommittedLen
        self.newCommittedLen = newCommittedLen
        self.newCommitReason = newCommitReason
        self.sameRaw = sameRaw
        self.kanaDistance = kanaDistance
        self.kanaOverlapRatio = kanaOverlapRatio
        self.surfaceChanged = surfaceChanged
        self.likelyForcedCorrection = likelyForcedCorrection
        self.prevRaw = prevRaw
        self.prevCommittedText = prevCommittedText
        self.newRaw = newRaw
        self.newCommittedText = newCommittedText
    }
}

/// Tracks post-commit backspace/delete activity and classifies a subsequent
/// commit as a likely forced correction for privacy-safe usage telemetry.
public struct TyperetPostCommitCorrectionTracker: Sendable {
    private struct LastCommit: Sendable {
        var compositionID: String?
        var rawInput: String
        var committedText: String
        var timestamp: Date
        var clientIdentity: TyperetClientIdentity?
    }

    public static let defaultWindow: TimeInterval = 15.0
    private static let shortBackspaceLimit = 3
    private static let trackedCommitReasons: Set<String> = [
        "slow_conversion",
        "candidate_enter",
        "auto_chunk_conversion",
        "candidate_then_input",
    ]

    public let window: TimeInterval
    private var lastCommit: LastCommit?
    private var deletedChars = 0
    private var firstDeleteAt: Date?

    public init(window: TimeInterval = Self.defaultWindow) {
        self.window = max(0, window)
    }

    public mutating func reset() {
        lastCommit = nil
        deletedChars = 0
        firstDeleteAt = nil
    }

    public mutating func recordDelete(
        clientIdentity: TyperetClientIdentity?,
        timestamp: Date = Date()
    ) {
        guard let lastCommit else {
            deletedChars = 0
            firstDeleteAt = nil
            return
        }
        guard lastCommit.clientIdentity == clientIdentity else {
            reset()
            return
        }
        let elapsed = timestamp.timeIntervalSince(lastCommit.timestamp)
        guard elapsed >= 0, elapsed <= window else {
            reset()
            return
        }
        if firstDeleteAt == nil {
            firstDeleteAt = timestamp
        }
        deletedChars += 1
    }

    public mutating func recordCommit(
        compositionID: String?,
        rawInput: String,
        committedText: String,
        commitReason: String,
        clientIdentity: TyperetClientIdentity?,
        timestamp: Date = Date()
    ) -> TyperetPostCommitCorrectionEvent? {
        defer {
            deletedChars = 0
            firstDeleteAt = nil
            lastCommit = LastCommit(
                compositionID: compositionID,
                rawInput: rawInput,
                committedText: committedText,
                timestamp: timestamp,
                clientIdentity: clientIdentity
            )
        }
        guard let lastCommit,
              deletedChars > 0,
              lastCommit.clientIdentity == clientIdentity,
              let firstDeleteAt
        else {
            return nil
        }
        let elapsed = timestamp.timeIntervalSince(lastCommit.timestamp)
        guard elapsed >= 0, elapsed <= window else {
            return nil
        }
        guard Self.trackedCommitReasons.contains(commitReason) else {
            return nil
        }

        let newKana = TyperetRomajiKana.romajiToHiragana(rawInput)
        let fullPrevKana = TyperetRomajiKana.romajiToHiragana(lastCommit.rawInput)
        let (kanaDistance, kanaOverlapRatio, kanaComparable): (Int, Double, Bool)
        if !newKana.isEmpty && fullPrevKana.hasSuffix(newKana) {
            kanaDistance = 0
            kanaOverlapRatio = 1.0
            kanaComparable = true
        } else {
            let deletedPortion = Self.deletedRawPortion(
                prevRaw: lastCommit.rawInput,
                prevCommittedText: lastCommit.committedText,
                deletedChars: deletedChars
            )
            let deletedKana = TyperetRomajiKana.romajiToHiragana(deletedPortion)
            kanaDistance = Self.levenshteinDistance(deletedKana, newKana)
            let maxKanaLen = max(deletedKana.count, newKana.count)
            kanaOverlapRatio = maxKanaLen > 0
                ? max(0, 1.0 - Double(kanaDistance) / Double(maxKanaLen))
                : 0
            kanaComparable = !deletedKana.isEmpty && !newKana.isEmpty
        }
        let deletedCommittedTail = String(
            lastCommit.committedText.suffix(min(deletedChars, lastCommit.committedText.count))
        )
        let surfaceChanged = deletedCommittedTail != committedText
        let sameRaw = !rawInput.isEmpty
            && (rawInput == lastCommit.rawInput || lastCommit.rawInput.hasSuffix(rawInput))
        let strongKanaOverlap = kanaComparable
            && (kanaOverlapRatio >= 0.5 || kanaDistance <= 1)
        let candidateEnterAfterShortBackspace = commitReason == "candidate_enter"
            && deletedChars <= Self.shortBackspaceLimit
        let likelyForcedCorrection = surfaceChanged
            && (sameRaw || strongKanaOverlap || candidateEnterAfterShortBackspace)
        let firstDeleteMs = max(
            0,
            Int((firstDeleteAt.timeIntervalSince(lastCommit.timestamp) * 1000).rounded())
        )

        return TyperetPostCommitCorrectionEvent(
            prevCompositionID: lastCommit.compositionID,
            newCompositionID: compositionID,
            elapsedMs: max(0, Int((elapsed * 1000).rounded())),
            firstDeleteMs: firstDeleteMs,
            deletedChars: deletedChars,
            prevCommittedLen: lastCommit.committedText.count,
            newCommittedLen: committedText.count,
            newCommitReason: commitReason,
            sameRaw: sameRaw,
            kanaDistance: kanaDistance,
            kanaOverlapRatio: kanaOverlapRatio,
            surfaceChanged: surfaceChanged,
            likelyForcedCorrection: likelyForcedCorrection,
            prevRaw: lastCommit.rawInput,
            prevCommittedText: lastCommit.committedText,
            newRaw: rawInput,
            newCommittedText: committedText
        )
    }

    private static func deletedRawPortion(
        prevRaw: String,
        prevCommittedText: String,
        deletedChars: Int
    ) -> String {
        let rawChars = Array(prevRaw)
        guard !rawChars.isEmpty else {
            return prevRaw
        }
        if deletedChars >= prevCommittedText.count || prevCommittedText.isEmpty {
            return prevRaw
        }
        let targetKanaCount = max(1, deletedChars)
        for length in 1...rawChars.count {
            let suffix = String(rawChars.suffix(length))
            if TyperetRomajiKana.romajiToHiragana(suffix).count >= targetKanaCount {
                return suffix
            }
        }
        return prevRaw
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty {
            return b.count
        }
        if b.isEmpty {
            return a.count
        }
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = Array(repeating: 0, count: b.count + 1)
            current[0] = i + 1
            for (j, cb) in b.enumerated() {
                let cost = ca == cb ? 0 : 1
                current[j + 1] = min(
                    previous[j + 1] + 1,
                    current[j] + 1,
                    previous[j] + cost
                )
            }
            previous = current
        }
        return previous[b.count]
    }
}
