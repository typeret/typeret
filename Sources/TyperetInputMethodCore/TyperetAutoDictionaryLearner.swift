import Foundation

public struct TyperetAutoDictionarySuggestion: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { reading }
    public var reading: String
    public var surface: String

    public init(
        reading: String,
        surface: String
    ) {
        self.reading = reading
        self.surface = surface
    }
}

/// Lazily loads `/usr/share/dict/words` (macOS built-in BSD web2 word list) once
/// into an in-memory lowercase `Set<String>` for fast OOV English filtering.
public final class TyperetEnglishWordList: @unchecked Sendable {
    public static let shared = TyperetEnglishWordList()

    private let lock = NSLock()
    private let filePath: String?
    private var loadedWords: Set<String>?

    public init(filePath: String = "/usr/share/dict/words") {
        self.filePath = filePath
        self.loadedWords = nil
    }

    public init(words: Set<String>) {
        self.filePath = nil
        self.loadedWords = Set(words.map { $0.lowercased() })
    }

    public func containsEnglishWord(_ lowercasedWord: String) -> Bool {
        let words = resolveWords()
        if words.contains(lowercasedWord) {
            return true
        }
        if lowercasedWord.count > 4 && lowercasedWord.hasSuffix("s") {
            let stem = String(lowercasedWord.dropLast())
            if words.contains(stem) {
                return true
            }
        }
        if lowercasedWord.count > 5 && lowercasedWord.hasSuffix("es") {
            let stem = String(lowercasedWord.dropLast(2))
            if words.contains(stem) {
                return true
            }
        }
        if lowercasedWord.count > 5 && lowercasedWord.hasSuffix("ed") {
            let stem2 = String(lowercasedWord.dropLast(2))
            let stem1 = String(lowercasedWord.dropLast())
            if words.contains(stem2) || words.contains(stem1) {
                return true
            }
            if stem2.count >= 3, let last = stem2.last, stem2.dropLast().last == last {
                if words.contains(String(stem2.dropLast())) {
                    return true
                }
            }
        }
        if lowercasedWord.count > 6 && lowercasedWord.hasSuffix("ing") {
            let stem = String(lowercasedWord.dropLast(3))
            if words.contains(stem) || words.contains(stem + "e") {
                return true
            }
            if stem.count >= 3, let last = stem.last, stem.dropLast().last == last {
                if words.contains(String(stem.dropLast())) {
                    return true
                }
            }
        }
        return false
    }

    private func resolveWords() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        if let loadedWords {
            return loadedWords
        }
        var parsed: Set<String> = []
        if let filePath, let content = try? String(contentsOfFile: filePath, encoding: .utf8) {
            parsed.reserveCapacity(240_000)
            content.enumerateLines { line, _ in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    parsed.insert(trimmed.lowercased())
                }
            }
        }
        loadedWords = parsed
        return parsed
    }
}

/// Pure in-memory mechanical learner for Method 1: observes pre-`forChunk`
/// `before`/`after` editing context and emits user-approvable OOV ASCII proper
/// noun suggestions (never writing pending candidates to disk and never
/// auto-mutating `dictionary.json` without approval).
public struct TyperetAutoDictionaryLearner: Sendable {
    public static let defaultMinOccurrences = 2
    public static let defaultMinSeparationSeconds: TimeInterval = 180.0
    public static let defaultMaxPendingKeys = 500
    public static let defaultPendingTTLSeconds: TimeInterval = 24.0 * 3600.0
    public static let defaultMaxQueuedSuggestions = 50

    private struct PendingCandidate: Sendable {
        var reading: String
        var occurrenceCount: Int
        var lastCountedAt: Date
        var surfaceCounts: [String: Int]
    }

    private let englishWordList: TyperetEnglishWordList
    private let minOccurrences: Int
    private let minSeparationSeconds: TimeInterval
    private let maxPendingKeys: Int
    private let pendingTTLSeconds: TimeInterval
    private let maxQueuedSuggestions: Int

    private var seenCompositionIDs: [String] = []
    private var seenCompositionIDSet: Set<String> = []
    private var lastObservedKeysByApp: [String: Set<String>] = [:]
    private var pendingByReading: [String: PendingCandidate] = [:]
    private var queuedSuggestions: [TyperetAutoDictionarySuggestion] = []
    private var sessionHandledReadings: Set<String> = []

    public init(
        englishWordList: TyperetEnglishWordList = .shared,
        minOccurrences: Int = Self.defaultMinOccurrences,
        minSeparationSeconds: TimeInterval = Self.defaultMinSeparationSeconds,
        maxPendingKeys: Int = Self.defaultMaxPendingKeys,
        pendingTTLSeconds: TimeInterval = Self.defaultPendingTTLSeconds,
        maxQueuedSuggestions: Int = Self.defaultMaxQueuedSuggestions
    ) {
        self.englishWordList = englishWordList
        self.minOccurrences = max(1, minOccurrences)
        self.minSeparationSeconds = max(0, minSeparationSeconds)
        self.maxPendingKeys = max(10, maxPendingKeys)
        self.pendingTTLSeconds = max(60, pendingTTLSeconds)
        self.maxQueuedSuggestions = max(1, maxQueuedSuggestions)
    }

    public var pendingSuggestions: [TyperetAutoDictionarySuggestion] {
        queuedSuggestions
    }

    @discardableResult
    public mutating func observe(
        compositionID: String?,
        editingContext: TyperetEditingContext?,
        appKey: String,
        existingDictionary: TyperetUserDictionary,
        now: Date = Date()
    ) -> [TyperetAutoDictionarySuggestion] {
        guard let editingContext, editingContext.hasTextContext else {
            return []
        }
        if let compositionID, !compositionID.isEmpty {
            if seenCompositionIDSet.contains(compositionID) {
                return []
            }
            seenCompositionIDs.append(compositionID)
            seenCompositionIDSet.insert(compositionID)
            if seenCompositionIDs.count > 128 {
                let evicted = seenCompositionIDs.removeFirst()
                seenCompositionIDSet.remove(evicted)
            }
        }

        pruneExpiredPending(now: now)

        let extracted = Self.extractCandidateTokens(
            before: editingContext.before,
            after: editingContext.after,
            beforeTruncated: editingContext.beforeTruncated,
            afterTruncated: editingContext.afterTruncated,
            englishWordList: englishWordList
        )
        let normalizedAppKey = appKey.isEmpty ? "__unknown__" : appKey
        let previousKeys = lastObservedKeysByApp[normalizedAppKey] ?? []
        let currentKeys = Set(extracted.map(\.reading))
        lastObservedKeysByApp[normalizedAppKey] = currentKeys

        let existingReadings = Set(existingDictionary.entries.map(\.reading))
        let suppressedReadings = existingDictionary.suppressedAutoReadings
        let queuedReadings = Set(queuedSuggestions.map(\.reading))

        var updatedReadings: [String] = []
        var updatedReadingSet: Set<String> = []
        for item in extracted {
            let key = item.reading
            guard !previousKeys.contains(key) else {
                continue
            }
            if existingReadings.contains(key)
                || suppressedReadings.contains(key)
                || queuedReadings.contains(key)
                || sessionHandledReadings.contains(key)
            {
                pendingByReading.removeValue(forKey: key)
                continue
            }
            if var existing = pendingByReading[key] {
                existing.surfaceCounts[item.surface, default: 0] += 1
                if now.timeIntervalSince(existing.lastCountedAt) >= minSeparationSeconds {
                    existing.occurrenceCount += 1
                    existing.lastCountedAt = now
                }
                pendingByReading[key] = existing
            } else {
                pendingByReading[key] = PendingCandidate(
                    reading: key,
                    occurrenceCount: 1,
                    lastCountedAt: now,
                    surfaceCounts: [item.surface: 1]
                )
            }
            if updatedReadingSet.insert(key).inserted {
                updatedReadings.append(key)
            }
        }

        trimPendingCapacityIfNeeded()

        var newlyPromoted: [TyperetAutoDictionarySuggestion] = []
        for key in updatedReadings {
            guard let candidate = pendingByReading[key],
                  candidate.occurrenceCount >= minOccurrences
            else {
                continue
            }
            guard queuedSuggestions.count < maxQueuedSuggestions else {
                break
            }
            if isParticleGluedVariant(
                reading: key,
                existingReadings: existingReadings,
                queuedReadings: Set(queuedSuggestions.map(\.reading))
            ) {
                continue
            }
            if hasEditDistanceOneConflict(
                candidate: candidate,
                existingReadings: existingReadings,
                queuedReadings: Set(queuedSuggestions.map(\.reading))
            ) {
                continue
            }
            let surface = Self.chooseCanonicalSurface(from: candidate.surfaceCounts, fallback: key)
            guard let normalized = try? TyperetUserDictionary.normalize(reading: key, surface: surface) else {
                continue
            }
            let suggestion = TyperetAutoDictionarySuggestion(
                reading: normalized.reading,
                surface: normalized.surface
            )
            queuedSuggestions.append(suggestion)
            newlyPromoted.append(suggestion)
            pendingByReading.removeValue(forKey: key)
        }

        return newlyPromoted
    }

    @discardableResult
    public mutating func markHandled(reading: String) -> TyperetAutoDictionarySuggestion? {
        let key = reading.lowercased()
        sessionHandledReadings.insert(key)
        pendingByReading.removeValue(forKey: key)
        guard let index = queuedSuggestions.firstIndex(where: { $0.reading == key }) else {
            return nil
        }
        return queuedSuggestions.remove(at: index)
    }

    public mutating func pruneAgainst(dictionary: TyperetUserDictionary) {
        let existingReadings = Set(dictionary.entries.map(\.reading))
        let suppressedReadings = dictionary.suppressedAutoReadings
        queuedSuggestions.removeAll { suggestion in
            existingReadings.contains(suggestion.reading) || suppressedReadings.contains(suggestion.reading)
        }
        for key in existingReadings.union(suppressedReadings) {
            pendingByReading.removeValue(forKey: key)
        }
    }

    private mutating func pruneExpiredPending(now: Date) {
        pendingByReading = pendingByReading.filter { _, candidate in
            now.timeIntervalSince(candidate.lastCountedAt) <= pendingTTLSeconds
        }
    }

    private mutating func trimPendingCapacityIfNeeded() {
        guard pendingByReading.count > maxPendingKeys else {
            return
        }
        let sorted = pendingByReading.values.sorted { lhs, rhs in
            if lhs.occurrenceCount != rhs.occurrenceCount {
                return lhs.occurrenceCount > rhs.occurrenceCount
            }
            return lhs.lastCountedAt > rhs.lastCountedAt
        }
        var kept: [String: PendingCandidate] = [:]
        kept.reserveCapacity(maxPendingKeys)
        for item in sorted.prefix(maxPendingKeys) {
            kept[item.reading] = item
        }
        pendingByReading = kept
    }

    private func isParticleGluedVariant(
        reading: String,
        existingReadings: Set<String>,
        queuedReadings: Set<String>
    ) -> Bool {
        guard reading.count >= 6 else {
            return false
        }
        for suffix in Self.romajiParticleSuffixes {
            if reading.hasSuffix(suffix) {
                let stem = String(reading.dropLast(suffix.count))
                if stem.count >= 4
                    && (existingReadings.contains(stem)
                        || queuedReadings.contains(stem)
                        || pendingByReading[stem] != nil)
                {
                    return true
                }
            }
        }
        return false
    }

    private func hasEditDistanceOneConflict(
        candidate: PendingCandidate,
        existingReadings: Set<String>,
        queuedReadings: Set<String>
    ) -> Bool {
        guard candidate.reading.count >= 5 else {
            return false
        }
        for existing in existingReadings {
            guard existing != candidate.reading, existing.count >= 5 else { continue }
            if Self.levenshteinDistanceAtMostOne(candidate.reading, existing) == 1 {
                return true
            }
        }
        for queued in queuedReadings {
            guard queued != candidate.reading, queued.count >= 5 else { continue }
            if Self.levenshteinDistanceAtMostOne(candidate.reading, queued) == 1 {
                return true
            }
        }
        for (otherKey, other) in pendingByReading {
            guard otherKey != candidate.reading, otherKey.count >= 5 else { continue }
            if Self.levenshteinDistanceAtMostOne(candidate.reading, otherKey) == 1 {
                if other.occurrenceCount >= candidate.occurrenceCount {
                    return true
                }
            }
        }
        return false
    }

    static func chooseCanonicalSurface(from counts: [String: Int], fallback: String) -> String {
        guard !counts.isEmpty else {
            return fallback
        }
        let total = counts.values.reduce(0, +)
        let nonLower = counts.filter { $0.key != $0.key.lowercased() }
        if let bestNonLower = nonLower.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }) {
            if total > 0 && Double(bestNonLower.value) / Double(total) >= 0.4 {
                return bestNonLower.key
            }
        }
        return counts.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        })?.key ?? fallback
    }

    static func extractCandidateTokens(
        before: String,
        after: String,
        beforeTruncated: Bool,
        afterTruncated: Bool,
        englishWordList: TyperetEnglishWordList
    ) -> [(reading: String, surface: String)] {
        var results: [(reading: String, surface: String)] = []
        let segments: [(text: String, isBefore: Bool, truncated: Bool)] = [
            (before, true, beforeTruncated),
            (after, false, afterTruncated)
        ]

        for segment in segments {
            guard !segment.text.isEmpty else { continue }
            var cleaned = segment.text
            if segment.truncated {
                cleaned = segment.isBefore
                    ? replacingMatches(of: leadingTruncatedTokenRegex, in: cleaned, with: " ")
                    : replacingMatches(of: trailingTruncatedTokenRegex, in: cleaned, with: " ")
            }
            cleaned = replacingMatches(of: urlRegex, in: cleaned, with: " ")
            cleaned = replacingMatches(of: emailRegex, in: cleaned, with: " ")
            cleaned = replacingMatches(of: secretAssignmentRegex, in: cleaned, with: " ")
            cleaned = replacingMatches(of: genericKeyValueRegex, in: cleaned, with: " ")
            cleaned = replacingMatches(of: secretPrefixRegex, in: cleaned, with: " ")
            cleaned = replacingMatches(of: filesystemPathRegex, in: cleaned, with: " ")

            let nsCleaned = cleaned as NSString
            let fullRange = NSRange(location: 0, length: nsCleaned.length)
            for match in asciiTokenRegex.matches(in: cleaned, options: [], range: fullRange) {
                guard match.numberOfRanges >= 2 else { continue }
                let rawToken = nsCleaned.substring(with: match.range(at: 1))
                let token = rawToken.trimmingCharacters(in: edgePunctuationSet)
                guard token.count >= 3, token.count <= 32 else { continue }
                let key = token.lowercased()
                guard isEligibleToken(token: token, lowercased: key, englishWordList: englishWordList) else {
                    continue
                }
                guard let normalized = try? TyperetUserDictionary.normalize(reading: key, surface: token) else {
                    continue
                }
                results.append((reading: normalized.reading, surface: normalized.surface))
            }
        }
        return results
    }

    private static func isEligibleToken(
        token: String,
        lowercased key: String,
        englishWordList: TyperetEnglishWordList
    ) -> Bool {
        if commonStopwords.contains(key) {
            return false
        }
        if !key.unicodeScalars.contains(where: { (0x61...0x7A).contains($0.value) }) {
            return false
        }
        if matches(versionRegex, token)
            || matches(shortAlnumCodeRegex, token)
            || matches(fileExtensionRegex, token)
            || matches(hexHashRegex, key)
        {
            return false
        }
        let hyphenCount = key.filter { $0 == "-" }.count
        let underscoreCount = key.filter { $0 == "_" }.count
        let dotCount = key.filter { $0 == "." }.count
        if hyphenCount >= 2 || underscoreCount >= 2 || dotCount >= 2 {
            return false
        }
        if key.unicodeScalars.contains(where: { (0x30...0x39).contains($0.value) })
            && !matches(allowedProductDigitRegex, key)
        {
            return false
        }
        // Reject ASCII words that collapse completely to Japanese hiragana so D:
        // never shadows native Japanese words (e.g., `kakudo`, `mita`, `fedora`).
        // Allow long ALL-CAPS acronyms (>=5, e.g. `AJIMEE`) since they are approved by the user.
        let hiragana = TyperetRomajiKana.romajiToHiragana(key)
        if isPureHiragana(hiragana) {
            let isLongAllCaps = token.count >= 5
                && token == token.uppercased()
                && token != token.lowercased()
            if !isLongAllCaps {
                return false
            }
        }
        let inEnglishDict = englishWordList.containsEnglishWord(key)
        if inEnglishDict && !isStructuralProperNoun(token) {
            return false
        }
        return true
    }

    private static func isStructuralProperNoun(_ token: String) -> Bool {
        if token.contains(".") && !matches(fileExtensionRegex, token) {
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 2,
               parts[0].count >= 2,
               productDomainTLDs.contains(parts[1].lowercased())
            {
                return true
            }
        }
        let chars = Array(token)
        if chars.count >= 2 {
            let hasInteriorUpper = chars.dropFirst().contains { $0.isUppercase }
            let hasLower = chars.contains { $0.isLowercase }
            if hasInteriorUpper && hasLower {
                return true
            }
        }
        if token.count >= 4 && token == token.uppercased() && token != token.lowercased() {
            return true
        }
        return false
    }

    private static func isPureHiragana(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            (0x3041...0x3096).contains(scalar.value) || scalar.value == 0x30FC
        }
    }

    static func levenshteinDistanceAtMostOne(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let diff = abs(a.count - b.count)
        if diff > 1 {
            return 2
        }
        if a == b {
            return 0
        }
        if a.count == b.count {
            var mismatches = 0
            for i in 0..<a.count where a[i] != b[i] {
                mismatches += 1
                if mismatches > 1 { return 2 }
            }
            return mismatches
        }
        let shorter = a.count < b.count ? a : b
        let longer = a.count < b.count ? b : a
        var i = 0
        var j = 0
        var skipped = false
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] {
                i += 1
                j += 1
            } else if skipped {
                return 2
            } else {
                skipped = true
                j += 1
            }
        }
        return 1
    }

    private static func replacingMatches(
        of regex: NSRegularExpression,
        in text: String,
        with template: String
    ) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static let edgePunctuationSet = CharacterSet(charactersIn: "._+-")
    private static let productDomainTLDs: Set<String> = ["ai", "io", "dev", "app", "sh", "gg", "rs"]
    private static let romajiParticleSuffixes: [String] = ["no", "ni", "wo", "ha", "ga", "de", "to", "mo"]

    private static let leadingTruncatedTokenRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9._+-]+"#)
    private static let trailingTruncatedTokenRegex = try! NSRegularExpression(pattern: #"[A-Za-z0-9._+-]+$"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive])
    private static let emailRegex = try! NSRegularExpression(pattern: #"\S+@\S+"#)
    private static let secretAssignmentRegex = try! NSRegularExpression(
        pattern: #"\b(?:token|password|passwd|secret|api[_-]?key|auth|bearer)\s*[:=]\s*\S+"#,
        options: [.caseInsensitive]
    )
    private static let genericKeyValueRegex = try! NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9._+-]+"#)
    private static let secretPrefixRegex = try! NSRegularExpression(
        pattern: #"\b(?:sk-|pk-|ghp_|gho_|ghu_|ghs_|xox[baprs]-|AKIA|eyJ)[A-Za-z0-9._-]*"#
    )
    private static let filesystemPathRegex = try! NSRegularExpression(pattern: #"(?:~/|\s/)[A-Za-z0-9_./-]+"#)
    private static let asciiTokenRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_.@#$-])([A-Za-z][A-Za-z0-9._+-]{2,31})(?![A-Za-z0-9_-])"#
    )
    private static let versionRegex = try! NSRegularExpression(pattern: #"^[vV]\d+(?:\.\d+)*[a-z]?$"#)
    private static let shortAlnumCodeRegex = try! NSRegularExpression(
        pattern: #"^(?:\d+[A-Za-z]+|[A-Za-z]{1,2}\d+[A-Za-z0-9-]*)$"#
    )
    private static let fileExtensionRegex = try! NSRegularExpression(
        pattern: #"\.(?:py|rs|swift|ts|js|tsx|jsx|json|jsonl|md|sh|txt|yml|yaml|toml|csv|tsv|png|jpg|jpeg|gif|webp|bin|dic|app|log|lock|html|css|xml|sql|env)$"#,
        options: [.caseInsensitive]
    )
    private static let hexHashRegex = try! NSRegularExpression(pattern: #"^[0-9a-f]{7,}$"#, options: [.caseInsensitive])
    private static let allowedProductDigitRegex = try! NSRegularExpression(
        pattern: #"^(?:[a-z]+[0-9]|[a-z0-9]+-[0-9]+|[a-z][0-9][a-z]+)$"#
    )

    private static let commonStopwords: Set<String> = [
        "ok", "ng", "ai", "ui", "ux", "pr", "os", "id", "ip", "qa", "lr", "ce", "pp", "sp",
        "gpu", "cpu", "api", "cli", "ssh", "url", "tsv", "csv", "pdf", "ocr", "ime", "llm",
        "vlm", "sft", "dpo", "rpo", "ttl", "poc", "roi", "tps", "mac", "web", "app", "doc",
        "raw", "log", "run", "git", "bug", "fix", "dev", "min", "max", "avg", "top", "end",
        "step", "pass", "fail", "push", "pull", "edit", "sync", "stop", "test", "code",
        "data", "text", "mode", "plan", "fast", "high", "low", "base", "core", "main",
        "diff", "span", "dict", "eval", "gold", "norm", "json", "cron", "spot", "idle",
        "before", "after", "terms", "window", "context", "default", "commit", "merge",
        "issue", "issues", "phase", "stage", "batch", "cache", "token", "tokens",
        "model", "models", "prompt", "prompts", "score", "scores", "bench", "build",
        "local", "cloud", "server", "client", "worker", "thread", "script", "config",
        "demand", "online", "offline", "random", "prefix", "suffix", "filter", "review",
        "status", "output", "input", "result", "sample", "memory", "volume", "region",
        "google", "github", "gmail", "slack", "chrome", "apple", "linux", "macos",
        "python", "rust", "swift", "docker", "ubuntu", "android", "windows", "ondemand",
        "macbook"
    ]
}

/// Process-shared coordinator that runs `TyperetAutoDictionaryLearner` on a
/// background `.utility` serial queue and serializes dictionary approvals and
/// suppressions through `TyperetUserDictionaryStore.mutate`.
public final class TyperetAutoDictionaryCoordinator: @unchecked Sendable {
    public static let shared = TyperetAutoDictionaryCoordinator()
    public static let suggestionsDidChangeNotification = Notification.Name("TyperetAutoDictionarySuggestionsDidChange")
    public static let defaultMaxAutoLearnedEntries = 100

    private let queue = DispatchQueue(label: "app.typeret.auto-dictionary", qos: .utility)
    private let stateLock = NSLock()
    private let store: TyperetUserDictionaryStore
    private let maxAutoLearnedEntries: Int
    private var learner: TyperetAutoDictionaryLearner
    private var onNewSuggestions: (@Sendable ([TyperetAutoDictionarySuggestion]) -> Void)?
    private var onLogEvent: (@Sendable (String, [String: Any]) -> Void)?

    public init(
        store: TyperetUserDictionaryStore = .shared,
        learner: TyperetAutoDictionaryLearner = TyperetAutoDictionaryLearner(),
        maxAutoLearnedEntries: Int = TyperetAutoDictionaryCoordinator.defaultMaxAutoLearnedEntries
    ) {
        self.store = store
        self.learner = learner
        self.maxAutoLearnedEntries = max(1, maxAutoLearnedEntries)
    }

    public func configureCallbacks(
        onNewSuggestions: (@Sendable ([TyperetAutoDictionarySuggestion]) -> Void)?,
        onLogEvent: (@Sendable (String, [String: Any]) -> Void)? = nil
    ) {
        stateLock.lock()
        self.onNewSuggestions = onNewSuggestions
        self.onLogEvent = onLogEvent
        stateLock.unlock()
    }

    public func pendingSuggestions() -> [TyperetAutoDictionarySuggestion] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return learner.pendingSuggestions
    }

    public func observeAsync(
        compositionID: String?,
        editingContext: TyperetEditingContext?,
        appKey: String,
        enabled: Bool,
        now: Date = Date()
    ) {
        guard enabled, let editingContext, editingContext.hasTextContext else {
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            let dictionary = self.store.currentDictionary()
            let autoLearnedCount = dictionary.entries.filter { $0.source == .autoLearned }.count
            guard autoLearnedCount < self.maxAutoLearnedEntries else {
                return
            }
            self.stateLock.lock()
            let newSuggestions = self.learner.observe(
                compositionID: compositionID,
                editingContext: editingContext,
                appKey: appKey,
                existingDictionary: dictionary,
                now: now
            )
            let callback = self.onNewSuggestions
            let logCallback = self.onLogEvent
            let pendingCount = self.learner.pendingSuggestions.count
            self.stateLock.unlock()

            guard !newSuggestions.isEmpty else {
                return
            }
            logCallback?("dictionary.auto_suggested", [
                "new_count": newSuggestions.count,
                "pending_count": pendingCount
            ])
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: Self.suggestionsDidChangeNotification,
                    object: self
                )
            }
            callback?(newSuggestions)
        }
    }

    @discardableResult
    public func approve(reading: String) throws -> Bool {
        stateLock.lock()
        let key = reading.lowercased()
        let suggestion = learner.pendingSuggestions.first { $0.reading == key }
        let logCallback = onLogEvent
        stateLock.unlock()

        guard let suggestion else {
            postSuggestionsChanged()
            return false
        }

        let outcome = try store.mutate { dict -> Bool in
            if dict.containsReading(suggestion.reading) {
                return false
            }
            _ = try dict.addEntry(
                reading: suggestion.reading,
                surface: suggestion.surface,
                enabled: true,
                source: .autoLearned
            )
            return true
        }
        stateLock.lock()
        _ = learner.markHandled(reading: suggestion.reading)
        stateLock.unlock()

        if outcome.result {
            logCallback?("dictionary.auto_approved", [
                "added_count": 1,
                "total_entries": outcome.dictionary.entries.count,
                "enabled_entries": outcome.dictionary.enabledEntries.count
            ])
            postDictionaryChanged()
        }
        postSuggestionsChanged()
        return outcome.result
    }

    @discardableResult
    public func approveAll() throws -> Int {
        stateLock.lock()
        let allSuggestions = learner.pendingSuggestions
        let logCallback = onLogEvent
        stateLock.unlock()

        guard !allSuggestions.isEmpty else {
            return 0
        }

        let outcome = try store.mutate { dict -> Int in
            var added = 0
            for suggestion in allSuggestions {
                if dict.containsReading(suggestion.reading) {
                    continue
                }
                _ = try dict.addEntry(
                    reading: suggestion.reading,
                    surface: suggestion.surface,
                    enabled: true,
                    source: .autoLearned
                )
                added += 1
            }
            return added
        }
        stateLock.lock()
        for suggestion in allSuggestions {
            _ = learner.markHandled(reading: suggestion.reading)
        }
        stateLock.unlock()

        if outcome.result > 0 {
            logCallback?("dictionary.auto_approved", [
                "added_count": outcome.result,
                "total_entries": outcome.dictionary.entries.count,
                "enabled_entries": outcome.dictionary.enabledEntries.count
            ])
            postDictionaryChanged()
        }
        postSuggestionsChanged()
        return outcome.result
    }

    public func ignore(reading: String) throws {
        stateLock.lock()
        let key = reading.lowercased()
        let existing = learner.pendingSuggestions.first { $0.reading == key }
        let logCallback = onLogEvent
        stateLock.unlock()

        let targetReading = existing?.reading ?? reading
        let outcome = try store.mutate { dict -> Int in
            dict.suppressAutoReading(targetReading)
            return dict.suppressedAutoReadings.count
        }
        stateLock.lock()
        _ = learner.markHandled(reading: targetReading)
        stateLock.unlock()

        logCallback?("dictionary.auto_ignored", [
            "suppressed_count": outcome.result
        ])
        postSuggestionsChanged()
    }

    public func syncWithCurrentDictionary() {
        let dictionary = store.currentDictionary()
        stateLock.lock()
        learner.pruneAgainst(dictionary: dictionary)
        stateLock.unlock()
        postSuggestionsChanged()
    }

    private func postDictionaryChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: TyperetUserDictionaryStore.didChangeNotification,
                object: self
            )
        }
    }

    private func postSuggestionsChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.suggestionsDidChangeNotification,
                object: self
            )
        }
    }
}
