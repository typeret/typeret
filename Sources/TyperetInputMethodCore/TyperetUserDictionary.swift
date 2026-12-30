import Foundation

public enum TyperetUserDictionaryError: Error, Equatable, LocalizedError, Sendable {
    case invalidReading
    case invalidSurface
    case invalidFile(String)
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .invalidReading:
            return "読みはひらがな（カタカナ自動変換可）・長音、または英数字と記号 (- . _ + #) のみ入力できます（混在・空白・= は不可）"
        case .invalidSurface:
            return "単語は1行の空でない文字列を入力してください"
        case .invalidFile(let message):
            return message
        case .unavailable:
            return "ユーザー辞書ファイルの保存先を取得できません"
        }
    }
}

public enum TyperetUserDictionaryEntrySource: String, Equatable, Hashable, Sendable {
    case manual = "manual"
    case autoLearned = "auto_learned"
}

public struct TyperetUserDictionaryEntry: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var reading: String
    public var surface: String
    public var enabled: Bool
    public var source: TyperetUserDictionaryEntrySource

    public init(
        id: String = UUID().uuidString,
        reading: String,
        surface: String,
        enabled: Bool = true,
        source: TyperetUserDictionaryEntrySource = .manual
    ) {
        self.id = id
        self.reading = reading
        self.surface = surface
        self.enabled = enabled
        self.source = source
    }

    public var apiPayloadObject: [String: Any] {
        [
            "reading": reading,
            "surface": surface
        ]
    }
}

public struct TyperetUserDictionaryTSVImportResult: Equatable, Sendable {
    public var addedCount: Int
    public var duplicateCount: Int
    public var skippedInvalidCount: Int

    public init(addedCount: Int = 0, duplicateCount: Int = 0, skippedInvalidCount: Int = 0) {
        self.addedCount = addedCount
        self.duplicateCount = duplicateCount
        self.skippedInvalidCount = skippedInvalidCount
    }
}

public struct TyperetUserDictionary: Equatable, Sendable {
    public static let schemaVersion = 1

    public var entries: [TyperetUserDictionaryEntry]
    public var suppressedAutoReadings: Set<String>

    public init(
        entries: [TyperetUserDictionaryEntry] = [],
        suppressedAutoReadings: Set<String> = []
    ) {
        self.entries = entries
        self.suppressedAutoReadings = suppressedAutoReadings
    }

    public var enabledEntries: [TyperetUserDictionaryEntry] {
        entries.filter(\.enabled)
    }

    public static func defaultDictionaryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/typeret", isDirectory: true)
            .appendingPathComponent("dictionary.json")
    }

    /// Normalize and validate a v1 dictionary entry using the exact same rules
    /// as `rust/typeret-gateway/src/dictionary.rs`:
    /// - kana reading: hiragana (including small kana and `ゔ`) + `ー`; katakana
    ///   (including `ヴ`) is normalized to hiragana.
    /// - ASCII reading: ASCII alphanumerics + `- . _ + #`, normalized to lowercase.
    /// - mixed scripts, whitespace/newlines, and `=` in `reading` are rejected.
    /// - `surface` must be a non-empty single line (may contain `=`).
    ///
    /// Error messages never embed user-provided text.
    public static func normalize(reading: String, surface: String) throws -> (reading: String, surface: String) {
        if surface.isEmpty || surface.unicodeScalars.allSatisfy({ isWhitespaceScalar($0) }) {
            throw TyperetUserDictionaryError.invalidSurface
        }
        if surface.unicodeScalars.contains(where: { $0.value == 0x0A || $0.value == 0x0D }) {
            throw TyperetUserDictionaryError.invalidSurface
        }

        if reading.isEmpty {
            throw TyperetUserDictionaryError.invalidReading
        }
        for scalar in reading.unicodeScalars {
            if scalar.value == 0x3D /* '=' */ || scalar.value == 0x0A || scalar.value == 0x0D || isWhitespaceScalar(scalar) {
                throw TyperetUserDictionaryError.invalidReading
            }
        }

        var hiraganaScalars = String.UnicodeScalarView()
        hiraganaScalars.reserveCapacity(reading.unicodeScalars.count)
        var allHiragana = true
        for scalar in reading.unicodeScalars {
            let mapped = katakanaToHiraganaScalar(scalar)
            if !isHiraganaAllowedScalar(mapped) {
                allHiragana = false
                break
            }
            hiraganaScalars.append(mapped)
        }
        if allHiragana {
            return (String(hiraganaScalars), surface)
        }

        var asciiScalars = String.UnicodeScalarView()
        asciiScalars.reserveCapacity(reading.unicodeScalars.count)
        var allASCII = true
        for scalar in reading.unicodeScalars {
            guard let normalized = normalizeASCIIScalar(scalar) else {
                allASCII = false
                break
            }
            asciiScalars.append(normalized)
        }
        if allASCII {
            return (String(asciiScalars), surface)
        }

        throw TyperetUserDictionaryError.invalidReading
    }

    public static func makeEntry(
        id: String = UUID().uuidString,
        reading: String,
        surface: String,
        enabled: Bool = true,
        source: TyperetUserDictionaryEntrySource = .manual
    ) throws -> TyperetUserDictionaryEntry {
        let normalized = try normalize(reading: reading, surface: surface)
        let entryID = id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? UUID().uuidString
            : id
        return TyperetUserDictionaryEntry(
            id: entryID,
            reading: normalized.reading,
            surface: normalized.surface,
            enabled: enabled,
            source: source
        )
    }

    @discardableResult
    public mutating func addEntry(
        reading: String,
        surface: String,
        enabled: Bool = true,
        source: TyperetUserDictionaryEntrySource = .manual
    ) throws -> TyperetUserDictionaryEntry {
        let entry = try Self.makeEntry(
            reading: reading,
            surface: surface,
            enabled: enabled,
            source: source
        )
        if source == .manual {
            suppressedAutoReadings.remove(entry.reading)
        }
        entries.append(entry)
        return entry
    }

    @discardableResult
    public mutating func updateEntry(
        id: String,
        reading: String,
        surface: String,
        enabled: Bool,
        source: TyperetUserDictionaryEntrySource = .manual
    ) throws -> TyperetUserDictionaryEntry {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw TyperetUserDictionaryError.invalidFile("更新対象のエントリが見つかりません")
        }
        let updated = try Self.makeEntry(
            id: id,
            reading: reading,
            surface: surface,
            enabled: enabled,
            source: source
        )
        if source == .manual {
            suppressedAutoReadings.remove(updated.reading)
        }
        entries[index] = updated
        return updated
    }

    @discardableResult
    public mutating func setEnabled(id: String, enabled: Bool) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return false
        }
        entries[index].enabled = enabled
        return true
    }

    @discardableResult
    public mutating func removeEntry(id: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let removed = entries.remove(at: index)
        if removed.source == .autoLearned {
            suppressedAutoReadings.insert(removed.reading)
        }
        return true
    }

    public mutating func suppressAutoReading(_ reading: String) {
        if let normalized = try? Self.normalize(reading: reading, surface: reading) {
            suppressedAutoReadings.insert(normalized.reading)
        } else {
            let trimmed = reading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty {
                suppressedAutoReadings.insert(trimmed)
            }
        }
    }

    public func containsReading(_ reading: String) -> Bool {
        let normalizedKey = (try? Self.normalize(reading: reading, surface: reading).reading)
            ?? reading.lowercased()
        return entries.contains { $0.reading == normalizedKey }
    }

    /// Import entries from TSV (`reading\tsurface` per line; extra columns such as
    /// part-of-speech are ignored). Empty lines are skipped, duplicate normalized
    /// `(reading, surface)` pairs are skipped, and invalid rows are counted without
    /// embedding user-provided content.
    public mutating func importTSV(_ text: String) -> TyperetUserDictionaryTSVImportResult {
        var result = TyperetUserDictionaryTSVImportResult()
        var existingPairs = Set(entries.map { "\($0.reading)\u{1F}\($0.surface)" })

        let normalizedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let stripped = normalizedNewlines.hasPrefix("\u{FEFF}")
            ? String(normalizedNewlines.dropFirst())
            : normalizedNewlines

        for rawLine in stripped.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count >= 2 else {
                result.skippedInvalidCount += 1
                continue
            }
            let rawReading = String(columns[0])
            let rawSurface = String(columns[1])
            guard let normalized = try? Self.normalize(reading: rawReading, surface: rawSurface) else {
                result.skippedInvalidCount += 1
                continue
            }
            let pairKey = "\(normalized.reading)\u{1F}\(normalized.surface)"
            if existingPairs.contains(pairKey) {
                result.duplicateCount += 1
                continue
            }
            existingPairs.insert(pairKey)
            entries.append(
                TyperetUserDictionaryEntry(
                    id: UUID().uuidString,
                    reading: normalized.reading,
                    surface: normalized.surface,
                    enabled: true
                )
            )
            result.addedCount += 1
        }
        return result
    }

    public static func load(
        dictionaryURL: URL? = Self.defaultDictionaryURL(),
        fileManager: FileManager = .default
    ) throws -> TyperetUserDictionary {
        guard let dictionaryURL, fileManager.fileExists(atPath: dictionaryURL.path) else {
            return TyperetUserDictionary()
        }
        let data = try Data(contentsOf: dictionaryURL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TyperetUserDictionaryError.invalidFile("dictionary.json must contain a JSON object")
        }
        guard let rawEntries = object["entries"] as? [[String: Any]] else {
            if object["entries"] == nil {
                let suppressed = Self.parseSuppressedAutoReadings(object["suppressed_auto_readings"])
                return TyperetUserDictionary(entries: [], suppressedAutoReadings: suppressed)
            }
            throw TyperetUserDictionaryError.invalidFile("dictionary.json entries must be an array")
        }
        var parsed: [TyperetUserDictionaryEntry] = []
        parsed.reserveCapacity(rawEntries.count)
        for item in rawEntries {
            guard let reading = item["reading"] as? String,
                  let surface = item["surface"] as? String,
                  let normalized = try? Self.normalize(reading: reading, surface: surface)
            else {
                continue
            }
            let rawID = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
            let enabled = (item["enabled"] as? Bool) ?? true
            let source = (item["source"] as? String)
                .flatMap(TyperetUserDictionaryEntrySource.init(rawValue:)) ?? .manual
            parsed.append(
                TyperetUserDictionaryEntry(
                    id: id,
                    reading: normalized.reading,
                    surface: normalized.surface,
                    enabled: enabled,
                    source: source
                )
            )
        }
        let suppressed = Self.parseSuppressedAutoReadings(object["suppressed_auto_readings"])
        return TyperetUserDictionary(entries: parsed, suppressedAutoReadings: suppressed)
    }

    private static func parseSuppressedAutoReadings(_ value: Any?) -> Set<String> {
        guard let rawList = value as? [String] else {
            return []
        }
        var result: Set<String> = []
        for item in rawList {
            if let normalized = try? Self.normalize(reading: item, surface: item) {
                result.insert(normalized.reading)
            }
        }
        return result
    }

    public func save(
        dictionaryURL: URL? = Self.defaultDictionaryURL(),
        fileManager: FileManager = .default
    ) throws {
        guard let dictionaryURL else {
            throw TyperetUserDictionaryError.unavailable
        }
        let directory = dictionaryURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let entryObjects: [[String: Any]] = entries.map { entry in
            var obj: [String: Any] = [
                "id": entry.id,
                "reading": entry.reading,
                "surface": entry.surface,
                "enabled": entry.enabled
            ]
            if entry.source != .manual {
                obj["source"] = entry.source.rawValue
            }
            return obj
        }
        var payload: [String: Any] = [
            "schema_version": Self.schemaVersion,
            "entries": entryObjects
        ]
        if !suppressedAutoReadings.isEmpty {
            payload["suppressed_auto_readings"] = suppressedAutoReadings.sorted()
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dictionaryURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dictionaryURL.path)
    }

    private static func isWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func isHiraganaAllowedScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x3041...0x3096).contains(value) || value == 0x30FC
    }

    private static func katakanaToHiraganaScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let value = scalar.value
        if (0x30A1...0x30F6).contains(value), let mapped = Unicode.Scalar(value - 0x60) {
            return mapped
        }
        return scalar
    }

    private static func normalizeASCIIScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        let value = scalar.value
        if (0x41...0x5A).contains(value) {
            return Unicode.Scalar(value + 0x20)
        }
        if (0x61...0x7A).contains(value) || (0x30...0x39).contains(value) {
            return scalar
        }
        switch value {
        case 0x2E, // '.'
             0x5F, // '_'
             0x2B, // '+'
             0x23, // '#'
             0x2D: // '-'
            return scalar
        default:
            return nil
        }
    }
}

/// File-backed store for `~/.config/typeret/dictionary.json` with mtime-based
/// reload so external edits take effect immediately without restarting the IME.
public final class TyperetUserDictionaryStore: @unchecked Sendable {
    public static let shared = TyperetUserDictionaryStore()
    public static let didChangeNotification = Notification.Name("TyperetUserDictionaryDidChange")

    private struct FileSignature: Equatable {
        var exists: Bool
        var modificationDate: Date?
        var fileSize: UInt64?
        var inode: UInt64?
    }

    private let dictionaryURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private var cachedDictionary = TyperetUserDictionary()
    private var cachedSignature: FileSignature?

    public init(
        dictionaryURL: URL = TyperetUserDictionary.defaultDictionaryURL(),
        fileManager: FileManager = .default
    ) {
        self.dictionaryURL = dictionaryURL
        self.fileManager = fileManager
    }

    public func currentDictionary() -> TyperetUserDictionary {
        lock.lock()
        defer { lock.unlock() }
        reloadIfNeededLocked()
        return cachedDictionary
    }

    public func enabledEntries() -> [TyperetUserDictionaryEntry] {
        currentDictionary().enabledEntries
    }

    public func save(_ dictionary: TyperetUserDictionary) throws {
        lock.lock()
        defer { lock.unlock() }
        try dictionary.save(dictionaryURL: dictionaryURL, fileManager: fileManager)
        cachedDictionary = dictionary
        cachedSignature = currentFileSignatureLocked()
    }

    /// Atomically reloads the latest dictionary from disk, applies `transform`,
    /// and persists the updated dictionary under a single lock so concurrent
    /// manual edits and auto-dictionary approvals cannot clobber each other.
    /// Fails closed if an existing `dictionary.json` on disk cannot be parsed.
    @discardableResult
    public func mutate<T>(
        _ transform: (inout TyperetUserDictionary) throws -> T
    ) throws -> (result: T, dictionary: TyperetUserDictionary) {
        lock.lock()
        defer { lock.unlock() }
        try reloadStrictIfNeededLocked()
        var working = cachedDictionary
        let result = try transform(&working)
        if working != cachedDictionary || !fileManager.fileExists(atPath: dictionaryURL.path) {
            try working.save(dictionaryURL: dictionaryURL, fileManager: fileManager)
            cachedDictionary = working
            cachedSignature = currentFileSignatureLocked()
        }
        return (result, cachedDictionary)
    }

    private func reloadIfNeededLocked() {
        let signature = currentFileSignatureLocked()
        if signature == cachedSignature {
            return
        }
        if !signature.exists {
            cachedDictionary = TyperetUserDictionary()
            cachedSignature = signature
            return
        }
        if let loaded = try? TyperetUserDictionary.load(
            dictionaryURL: dictionaryURL,
            fileManager: fileManager
        ) {
            cachedDictionary = loaded
            cachedSignature = signature
        }
    }

    private func reloadStrictIfNeededLocked() throws {
        let signature = currentFileSignatureLocked()
        if signature == cachedSignature {
            return
        }
        if !signature.exists {
            cachedDictionary = TyperetUserDictionary()
            cachedSignature = signature
            return
        }
        let loaded = try TyperetUserDictionary.load(
            dictionaryURL: dictionaryURL,
            fileManager: fileManager
        )
        cachedDictionary = loaded
        cachedSignature = signature
    }

    private func currentFileSignatureLocked() -> FileSignature {
        guard fileManager.fileExists(atPath: dictionaryURL.path),
              let attrs = try? fileManager.attributesOfItem(atPath: dictionaryURL.path)
        else {
            return FileSignature(exists: false, modificationDate: nil, fileSize: nil, inode: nil)
        }
        let modDate = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.uint64Value
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        return FileSignature(exists: true, modificationDate: modDate, fileSize: size, inode: inode)
    }
}
