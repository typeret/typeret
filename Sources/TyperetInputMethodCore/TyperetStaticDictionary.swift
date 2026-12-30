import Foundation

public enum TyperetStaticDictionaryError: Error, Equatable, LocalizedError, Sendable {
    case invalidFormat
    case unsupportedVersion(UInt32)
    case truncated

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "静的辞書のヘッダーが不正です"
        case .unsupportedVersion(let version):
            return "静的辞書のバージョンが未対応です: \(version)"
        case .truncated:
            return "静的辞書データが途中で終わっています"
        }
    }
}

/// Memory-mappable, sorted reading -> candidate index generated from the Mozc
/// OSS dictionary.  Instances are immutable after loading, so lookups are
/// allocation-light and safe to share.
public final class TyperetStaticDictionary: @unchecked Sendable {
    public static let magic: [UInt8] = Array("TRDICT01".utf8)
    public static let supportedVersion: UInt32 = 1
    public static let resourceName = "typeret-static-dictionary"
    public static let resourceExtension = "bin"

    private let data: Data
    private let keyCount: Int
    private let offsetsOffset: Int
    private let recordsOffset: Int

    public init(url: URL) throws {
        let loaded = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard loaded.count >= 32 else {
            throw TyperetStaticDictionaryError.truncated
        }
        let bytes = try loaded.withUnsafeBytes { raw -> (count: Int, offsets: Int, records: Int) in
            let base = raw.bindMemory(to: UInt8.self)
            for index in 0..<TyperetStaticDictionary.magic.count {
                guard base[index] == TyperetStaticDictionary.magic[index] else {
                    throw TyperetStaticDictionaryError.invalidFormat
                }
            }
            func readUInt32(_ offset: Int) -> UInt32 {
                UInt32(base[offset])
                    | (UInt32(base[offset + 1]) << 8)
                    | (UInt32(base[offset + 2]) << 16)
                    | (UInt32(base[offset + 3]) << 24)
            }
            func readUInt64(_ offset: Int) -> UInt64 {
                var value: UInt64 = 0
                for shift in 0..<8 {
                    value |= UInt64(base[offset + shift]) << UInt64(shift * 8)
                }
                return value
            }
            let version = readUInt32(8)
            guard version == TyperetStaticDictionary.supportedVersion else {
                throw TyperetStaticDictionaryError.unsupportedVersion(version)
            }
            let count = Int(readUInt32(12))
            let offsets = readUInt64(16)
            let records = readUInt64(24)
            guard offsets == 32,
                  records <= UInt64(raw.count),
                  offsets <= records
            else {
                throw TyperetStaticDictionaryError.truncated
            }
            let offsetBytes = count.multipliedReportingOverflow(by: 4)
            guard !offsetBytes.overflow,
                  UInt64(32 + offsetBytes.partialValue) <= records
            else {
                throw TyperetStaticDictionaryError.truncated
            }
            return (count, Int(offsets), Int(records))
        }
        self.data = loaded
        self.keyCount = bytes.count
        self.offsetsOffset = bytes.offsets
        self.recordsOffset = bytes.records
    }

    public var readingCount: Int {
        keyCount
    }

    public func lookup(_ reading: String) -> [String] {
        guard !reading.isEmpty, keyCount > 0 else {
            return []
        }
        let target = Array(reading.utf8)
        return data.withUnsafeBytes { raw -> [String] in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return []
            }
            let totalCount = raw.count
            func readUInt16(_ offset: Int) -> Int {
                Int(base[offset]) | (Int(base[offset + 1]) << 8)
            }
            func readUInt32(_ offset: Int) -> Int {
                Int(base[offset])
                    | (Int(base[offset + 1]) << 8)
                    | (Int(base[offset + 2]) << 16)
                    | (Int(base[offset + 3]) << 24)
            }
            func recordPosition(for index: Int) -> Int {
                recordsOffset + readUInt32(offsetsOffset + index * 4)
            }
            func compareKey(recordPosition: Int, target: [UInt8]) -> Int {
                let keyLength = readUInt16(recordPosition)
                let keyStart = recordPosition + 2
                guard keyStart + keyLength <= totalCount else {
                    return 1
                }
                let common = min(keyLength, target.count)
                var offset = 0
                while offset < common {
                    let left = base[keyStart + offset]
                    let right = target[offset]
                    if left < right {
                        return -1
                    }
                    if left > right {
                        return 1
                    }
                    offset += 1
                }
                if keyLength < target.count {
                    return -1
                }
                if keyLength > target.count {
                    return 1
                }
                return 0
            }

            var lower = 0
            var upper = keyCount - 1
            var matchedIndex: Int?
            while lower <= upper {
                let middle = lower + (upper - lower) / 2
                let position = recordPosition(for: middle)
                guard position + 2 <= totalCount else {
                    return []
                }
                let comparison = compareKey(recordPosition: position, target: target)
                if comparison == 0 {
                    matchedIndex = middle
                    break
                }
                if comparison < 0 {
                    lower = middle + 1
                } else {
                    upper = middle - 1
                }
            }
            guard let matchedIndex else {
                return []
            }
            let position = recordPosition(for: matchedIndex)
            guard position + 2 <= totalCount else {
                return []
            }
            let keyLength = readUInt16(position)
            let countOffset = position + 2 + keyLength
            guard countOffset < totalCount else {
                return []
            }
            let candidateCount = Int(base[countOffset])
            var cursor = countOffset + 1
            var candidates: [String] = []
            candidates.reserveCapacity(candidateCount)
            for _ in 0..<candidateCount {
                guard cursor + 2 <= totalCount else {
                    return []
                }
                let surfaceLength = readUInt16(cursor)
                cursor += 2
                guard cursor + surfaceLength <= totalCount else {
                    return []
                }
                let buffer = UnsafeBufferPointer(
                    start: base.advanced(by: cursor),
                    count: surfaceLength
                )
                candidates.append(String(decoding: buffer, as: UTF8.self))
                cursor += surfaceLength
            }
            return candidates
        }
    }

    /// Resolves the bundled resource without touching the filesystem until the
    /// first candidate lookup.  The installed app finds the file in
    /// Contents/Resources; development tools/tests can override the lookup via
    /// TYPERET_STATIC_DICTIONARY_PATH.
    public static func defaultResourceURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        if let override = environment["TYPERET_STATIC_DICTIONARY_PATH"],
           !override.isEmpty,
           fileManager.fileExists(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let url = bundle.url(
            forResource: resourceName,
            withExtension: resourceExtension
        ), fileManager.fileExists(atPath: url.path) {
            return url
        }
        if let resourceURL = bundle.resourceURL {
            let candidate = resourceURL.appendingPathComponent(
                "\(resourceName).\(resourceExtension)"
            )
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let workingDirectory = fileManager.currentDirectoryPath
        if !workingDirectory.isEmpty {
            let developmentCandidate = URL(fileURLWithPath: workingDirectory)
                .appendingPathComponent("Resources/\(resourceName).\(resourceExtension)")
            if fileManager.fileExists(atPath: developmentCandidate.path) {
                return developmentCandidate
            }
        }
        return nil
    }
}

/// Lazily loads the process-wide static dictionary.  Startup and idle input do
/// not touch the resource; the first Tab candidate request maps the file.
public final class TyperetStaticDictionaryStore: @unchecked Sendable {
    public static let shared = TyperetStaticDictionaryStore()

    private let lock = NSLock()
    private var dictionary: TyperetStaticDictionary?
    private var didAttemptLoad = false

    public init() {}

    public func current() -> TyperetStaticDictionary? {
        lock.lock()
        defer { lock.unlock() }
        if !didAttemptLoad {
            didAttemptLoad = true
            if let url = TyperetStaticDictionary.defaultResourceURL() {
                dictionary = try? TyperetStaticDictionary(url: url)
            }
        }
        return dictionary
    }
}
