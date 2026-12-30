import Foundation

public struct TyperetAutoChunkSplitMatch: Equatable, Sendable {
    public var rawPrefix: String
    public var conversionRawInput: String
    public var trailingWhitespace: String

    public init(
        rawPrefix: String,
        conversionRawInput: String,
        trailingWhitespace: String = ""
    ) {
        self.rawPrefix = rawPrefix
        self.conversionRawInput = conversionRawInput
        self.trailingWhitespace = trailingWhitespace
    }
}

public struct TyperetBoundarySplitProbe: Equatable, Sendable {
    public var lockedPrefixLength: Int
    public var leadingWhitespace: String
    public var body: String

    public init(
        lockedPrefixLength: Int,
        leadingWhitespace: String,
        body: String
    ) {
        self.lockedPrefixLength = lockedPrefixLength
        self.leadingWhitespace = leadingWhitespace
        self.body = body
    }
}

/// Pure, thin polling cadence controller for ModernBERT boundary splitting.
///
/// The client applies zero linguistic rules (no punctuation heuristics, no fixed
/// 15-char minimum commit length, no 10-char lookahead rule). All split vs. wait
/// decisions are delegated to the ModernBERT model itself:
///   - Start polling once the unlocked body reaches `triggerLength` (loaded from
///     `mlx_splitter_meta.json`, default 12 chars).
///   - On `WAIT`, poll again after `retryStep` (default +2 chars) purely as a
///     lightweight compute throttle.
///   - Accept any model `splitIdx` strictly before the live cursor
///     (`minCommitLength <= splitIdx <= body.count - tailMargin`, defaults 1 and 1)
///     and reset the cadence for the remaining suffix.
public struct TyperetBoundarySplitterTrigger: Equatable, Sendable {
    public static let defaultTriggerLength = 12
    public static let defaultRetryStep = 2
    public static let defaultMinCommitLength = 1
    public static let defaultTailMargin = 1

    public var triggerLength: Int
    public var retryStep: Int
    public var minCommitLength: Int
    public var tailMargin: Int

    public private(set) var nextTriggerLength: Int
    public private(set) var lastLockedPrefixLength: Int = 0

    public init(
        triggerLength: Int = Self.defaultTriggerLength,
        retryStep: Int = Self.defaultRetryStep,
        minCommitLength: Int = Self.defaultMinCommitLength,
        tailMargin: Int = Self.defaultTailMargin
    ) {
        self.triggerLength = max(2, triggerLength)
        self.retryStep = max(1, retryStep)
        self.minCommitLength = max(1, minCommitLength)
        self.tailMargin = max(1, tailMargin)
        self.nextTriggerLength = self.triggerLength
    }

    /// Loads cadence and span settings from `mlx_splitter_meta.json` when present,
    /// falling back to the model-driven defaults (`12/+2, m1, t1`).
    public static func fromModelMeta(in directory: URL) -> TyperetBoundarySplitterTrigger {
        let metaURL = directory.appendingPathComponent("mlx_splitter_meta.json")
        guard let data = try? Data(contentsOf: metaURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return TyperetBoundarySplitterTrigger()
        }
        let triggerLen = (obj["trigger_len"] as? NSNumber)?.intValue ?? defaultTriggerLength
        let retryStep = (obj["retry_step"] as? NSNumber)?.intValue ?? defaultRetryStep
        let minCommit = (obj["min_commit_len"] as? NSNumber)?.intValue ?? defaultMinCommitLength
        let tailMargin = (obj["tail_margin"] as? NSNumber)?.intValue ?? defaultTailMargin
        return TyperetBoundarySplitterTrigger(
            triggerLength: triggerLen,
            retryStep: retryStep,
            minCommitLength: minCommit,
            tailMargin: tailMargin
        )
    }

    public mutating func reset() {
        nextTriggerLength = triggerLength
        lastLockedPrefixLength = 0
    }

    public mutating func nextProbe(
        lockedPrefixLength: Int,
        unlockedRawSuffix: String
    ) -> TyperetBoundarySplitProbe? {
        if lockedPrefixLength != lastLockedPrefixLength {
            lastLockedPrefixLength = lockedPrefixLength
            nextTriggerLength = triggerLength
        }
        let (leadingWhitespace, body) = Self.splitLeadingWhitespace(unlockedRawSuffix)
        if body.count < triggerLength {
            nextTriggerLength = triggerLength
            return nil
        }
        guard body.count >= nextTriggerLength else {
            return nil
        }
        return TyperetBoundarySplitProbe(
            lockedPrefixLength: lockedPrefixLength,
            leadingWhitespace: leadingWhitespace,
            body: body
        )
    }

    public mutating func recordWait(for probe: TyperetBoundarySplitProbe) {
        lastLockedPrefixLength = probe.lockedPrefixLength
        nextTriggerLength = max(triggerLength, probe.body.count + retryStep)
    }

    public mutating func recordSplitCommitted(nextLockedPrefixLength: Int) {
        lastLockedPrefixLength = nextLockedPrefixLength
        nextTriggerLength = triggerLength
    }

    /// Validates that `splitIdx` from `probe` still applies safely to `currentUnlockedRawSuffix`
    /// (the user may have appended characters after `probe.body`, but must not have edited inside it)
    /// and constructs the exact prefix/conversion/whitespace slices.
    public func makeMatch(
        splitIdx: Int,
        probe: TyperetBoundarySplitProbe,
        currentUnlockedRawSuffix: String
    ) -> (leadingWhitespace: String, match: TyperetAutoChunkSplitMatch)? {
        guard splitIdx >= minCommitLength,
              splitIdx <= probe.body.count - tailMargin
        else {
            return nil
        }
        let (curLeading, curBody) = Self.splitLeadingWhitespace(currentUnlockedRawSuffix)
        guard curLeading == probe.leadingWhitespace,
              curBody.hasPrefix(probe.body)
        else {
            return nil
        }
        let probeChars = Array(probe.body)
        var conversionEnd = splitIdx
        while conversionEnd > 0 && Self.isInlineWhitespace(probeChars[conversionEnd - 1]) {
            conversionEnd -= 1
        }
        var tailStart = splitIdx
        while tailStart < probeChars.count && Self.isInlineWhitespace(probeChars[tailStart]) {
            tailStart += 1
        }
        guard conversionEnd > 0, tailStart < curBody.count else {
            return nil
        }
        let conversionRawInput = String(probeChars[0..<conversionEnd])
        guard !conversionRawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let match = TyperetAutoChunkSplitMatch(
            rawPrefix: String(probeChars[0..<tailStart]),
            conversionRawInput: conversionRawInput,
            trailingWhitespace: String(probeChars[conversionEnd..<tailStart])
        )
        return (curLeading, match)
    }

    public static func splitLeadingWhitespace(_ text: String) -> (leadingWhitespace: String, body: String) {
        let leadingCount = text.prefix(while: { $0.isWhitespace }).count
        guard leadingCount > 0 else {
            return ("", text)
        }
        return (String(text.prefix(leadingCount)), String(text.dropFirst(leadingCount)))
    }

    private static func isInlineWhitespace(_ ch: Character) -> Bool {
        ch == " " || ch == "\t"
    }
}

public enum TyperetBoundarySplitterPaths {
    public static let requiredFilenames = [
        "mlx_splitter.safetensors",
        "mlx_splitter_meta.json",
        "tokenizer.json"
    ]

    public static func defaultModelDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/typeret/boundary-splitter", isDirectory: true)
    }

    public static func bundledModelDirectoryURL(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent("boundary-splitter", isDirectory: true)
    }

    public static func resolveModelDirectoryURL(
        userModelDirectory: URL? = nil,
        bundledModelDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let candidates: [URL?] = [
            userModelDirectory ?? defaultModelDirectoryURL(fileManager: fileManager),
            bundledModelDirectory ?? bundledModelDirectoryURL(),
        ]
        for candidate in candidates.compactMap({ $0 }) {
            if hasRequiredModelFiles(in: candidate, fileManager: fileManager) {
                return candidate
            }
        }
        return nil
    }

    public static func hasRequiredModelFiles(
        in directory: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        requiredFilenames.allSatisfy { name in
            fileManager.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
    }

    public static func resolveEngineExecutable(
        helperDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let bundledHelperDirectory = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
        var candidates: [URL] = []
        if let helperDirectory {
            candidates.append(helperDirectory)
        }
        if !candidates.contains(where: {
            $0.standardizedFileURL == bundledHelperDirectory.standardizedFileURL
        }) {
            candidates.append(bundledHelperDirectory)
        }
        for dir in candidates {
            let engineURL = dir.appendingPathComponent("typeret-boundary-splitter")
            let metallibURL = dir.appendingPathComponent("mlx.metallib")
            if fileManager.isExecutableFile(atPath: engineURL.path),
               fileManager.fileExists(atPath: metallibURL.path) {
                return engineURL
            }
        }
        return nil
    }
}
