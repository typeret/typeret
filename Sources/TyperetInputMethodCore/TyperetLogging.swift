import Foundation

public enum TyperetLogLevel: String, Codable, Equatable, Sendable {
    case debug
    case info
    case error

    var priority: Int {
        switch self {
        case .debug:
            return 0
        case .info:
            return 1
        case .error:
            return 2
        }
    }

    func allows(_ level: TyperetLogLevel) -> Bool {
        level.priority >= priority
    }
}

public struct TyperetLoggingSettings: Equatable, Sendable {
    public static let defaultPreviewCharacters = 120
    public static let defaultConversionPreviewCharacters = 1024
    public static let defaultMaxBytes = 10_485_760
    public static let defaultRetentionDays = 90
    public static let defaultInMemoryMaxEntries = 500

    public var level: TyperetLogLevel
    public var previewCharacters: Int
    public var conversionPreviewCharacters: Int
    public var maxBytes: Int
    public var retentionDays: Int

    public init(
        level: TyperetLogLevel = .info,
        previewCharacters: Int = Self.defaultPreviewCharacters,
        conversionPreviewCharacters: Int = Self.defaultConversionPreviewCharacters,
        maxBytes: Int = Self.defaultMaxBytes,
        retentionDays: Int = Self.defaultRetentionDays
    ) {
        self.level = level
        self.previewCharacters = previewCharacters
        self.conversionPreviewCharacters = conversionPreviewCharacters
        self.maxBytes = maxBytes
        self.retentionDays = retentionDays
    }
}

public enum TyperetEventLogDestination: Equatable, Sendable {
    case inMemory(maxEntries: Int = TyperetLoggingSettings.defaultInMemoryMaxEntries)
    case file(URL)
}

public struct TyperetLogTextPreview: Equatable, Sendable {
    public var preview: String
    public var length: Int
    public var truncated: Bool

    public static func make(_ text: String, limit: Int) -> TyperetLogTextPreview {
        let limit = max(0, limit)
        let truncated = text.count > limit
        let preview = truncated ? String(text.prefix(limit)) : text
        return TyperetLogTextPreview(
            preview: preview,
            length: text.count,
            truncated: truncated
        )
    }

    public var jsonObject: [String: Any] {
        [
            "preview": preview,
            "len": length,
            "truncated": truncated
        ]
    }
}

public final class TyperetEventLogger: @unchecked Sendable {
    private let destination: TyperetEventLogDestination
    private let queue = DispatchQueue(label: "typeret.event.logger")
    private let fileManager: FileManager
    private var settings: TyperetLoggingSettings
    private var inMemoryLines: [String] = []
    private var activeDayKey: String?
    private var lastPruneDayKey: String?
    private lazy var timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private lazy var dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private lazy var archiveFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
        return formatter
    }()

    public var persistsToDisk: Bool {
        if case .file = destination {
            return true
        }
        return false
    }

    public init(
        destination: TyperetEventLogDestination = .inMemory(),
        settings: TyperetLoggingSettings = TyperetLoggingSettings(),
        fileManager: FileManager = .default
    ) {
        self.destination = destination
        self.settings = settings
        self.fileManager = fileManager
        if case .file(let logURL) = destination {
            try? fileManager.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
    }

    public convenience init(
        logURL: URL,
        settings: TyperetLoggingSettings = TyperetLoggingSettings(),
        fileManager: FileManager = .default
    ) {
        self.init(
            destination: .file(logURL),
            settings: settings,
            fileManager: fileManager
        )
    }

    public func currentSettings() -> TyperetLoggingSettings {
        queue.sync {
            settings
        }
    }

    public func recentLines() -> [String] {
        queue.sync {
            inMemoryLines
        }
    }

    public func log(
        level: TyperetLogLevel,
        event: String,
        component: String,
        sessionID: String,
        compositionID: String? = nil,
        requestID: Int? = nil,
        client: [String: Any]? = nil,
        data: [String: Any] = [:],
        date: Date = Date()
    ) {
        let payload = TyperetLogPayload(
            client: client,
            data: data
        )
        queue.async {
            guard self.settings.level.allows(level) else {
                return
            }
            let object: [String: Any] = [
                "ts": self.timestampFormatter.string(from: date),
                "level": level.rawValue,
                "event": event,
                "component": component,
                "session_id": sessionID,
                "composition_id": compositionID ?? NSNull(),
                "request_id": requestID ?? NSNull(),
                "client": payload.client ?? NSNull(),
                "data": payload.data
            ]
            guard JSONSerialization.isValidJSONObject(object),
                  let line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            else {
                return
            }
            switch self.destination {
            case .inMemory(let maxEntries):
                guard maxEntries > 0 else {
                    return
                }
                if let text = String(data: line, encoding: .utf8) {
                    if self.inMemoryLines.count >= maxEntries {
                        self.inMemoryLines.removeFirst(self.inMemoryLines.count - maxEntries + 1)
                    }
                    self.inMemoryLines.append(text)
                }
            case .file(let logURL):
                var data = line
                data.append(0x0A)
                self.prepareLog(logURL: logURL, additionalBytes: data.count, date: date)
                if self.fileManager.fileExists(atPath: logURL.path),
                   let handle = try? FileHandle(forWritingTo: logURL) {
                    defer {
                        try? handle.close()
                    }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: logURL)
                }
            }
        }
    }

    public func flush() {
        queue.sync {}
    }

    private func prepareLog(logURL: URL, additionalBytes: Int, date: Date) {
        let dayKey = dayFormatter.string(from: date)
        if activeDayKey == nil, fileManager.fileExists(atPath: logURL.path) {
            let modificationDate = (try? logURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            activeDayKey = dayFormatter.string(from: modificationDate ?? date)
        }
        if let activeDayKey, activeDayKey != dayKey {
            let modificationDate = (try? logURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            archiveActiveLog(logURL: logURL, namingDate: modificationDate ?? date)
        }
        self.activeDayKey = dayKey
        if lastPruneDayKey != dayKey {
            pruneExpiredArchives(logURL: logURL, referenceDate: date)
            lastPruneDayKey = dayKey
        }

        let maxBytes = settings.maxBytes
        guard maxBytes > 0 else {
            return
        }
        let currentSize = (try? fileManager.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?
            .intValue ?? 0
        guard currentSize > 0, currentSize + additionalBytes > maxBytes else {
            return
        }
        archiveActiveLog(logURL: logURL, namingDate: date)
    }

    private func archiveActiveLog(logURL: URL, namingDate: Date) {
        guard fileManager.fileExists(atPath: logURL.path) else {
            return
        }
        let directory = logURL.deletingLastPathComponent()
        let stem = logURL.deletingPathExtension().lastPathComponent
        let extensionName = logURL.pathExtension
        let timestamp = archiveFormatter.string(from: namingDate)
        var suffix = 0
        var archiveURL: URL
        repeat {
            let collisionSuffix = suffix == 0 ? "" : "-\(suffix)"
            archiveURL = directory.appendingPathComponent(
                "\(stem)-\(timestamp)\(collisionSuffix).\(extensionName)"
            )
            suffix += 1
        } while fileManager.fileExists(atPath: archiveURL.path)
        try? fileManager.moveItem(at: logURL, to: archiveURL)
    }

    private func pruneExpiredArchives(logURL: URL, referenceDate: Date) {
        let retentionInterval = TimeInterval(settings.retentionDays) * 24 * 60 * 60
        let cutoff = referenceDate.addingTimeInterval(-retentionInterval)
        let directory = logURL.deletingLastPathComponent()
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let stem = logURL.deletingPathExtension().lastPathComponent
        let archivePrefix = "\(stem)-"
        let archiveSuffix = ".\(logURL.pathExtension)"
        for url in urls where
            url.lastPathComponent.hasPrefix(archivePrefix)
                && url.lastPathComponent.hasSuffix(archiveSuffix) {
            let modificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modificationDate, modificationDate < cutoff {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}

private struct TyperetLogPayload: @unchecked Sendable {
    var client: [String: Any]?
    var data: [String: Any]
}
