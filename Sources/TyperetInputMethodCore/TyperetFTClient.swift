import Darwin
import Foundation

public enum TyperetFTError: Error, Equatable, LocalizedError {
    case invalidConfig(String)
    case httpStatus(Int, String, retryAfterSeconds: Int? = nil)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfig(let message):
            return message
        case .httpStatus(let status, let body, _):
            return "typeret FT Server returned HTTP \(status): \(body)"
        case .invalidResponse(let message):
            return message
        }
    }
}

public struct TyperetFTConfiguration: Equatable, Sendable {
    public static let cloudBaseURL = URL(string: "https://api.typeret.app/v1")!
    public static let schemaVersion = 1
    public static let didChangeNotification = Notification.Name("TyperetFTConfigurationDidChange")

    public var contextEnabled: Bool
    public var screenTermsEnabled: Bool
    public var screenTermsDebugLog: Bool
    public var autoChunkEnabled: Bool
    public var autoDictionaryEnabled: Bool
    public var autoUpdateCheckEnabled: Bool

    public init(
        contextEnabled: Bool = true,
        screenTermsEnabled: Bool = false,
        screenTermsDebugLog: Bool = false,
        autoChunkEnabled: Bool = true,
        autoDictionaryEnabled: Bool = true,
        autoUpdateCheckEnabled: Bool = true
    ) {
        self.contextEnabled = contextEnabled
        self.screenTermsEnabled = screenTermsEnabled
        self.screenTermsDebugLog = screenTermsDebugLog
        self.autoChunkEnabled = autoChunkEnabled
        self.autoDictionaryEnabled = autoDictionaryEnabled
        self.autoUpdateCheckEnabled = autoUpdateCheckEnabled
    }

    public var effectiveBaseURL: URL {
        Self.cloudBaseURL
    }

    public static func defaultConfigURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/typeret", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    public static func load(
        configURL: URL? = Self.defaultConfigURL(),
        fileManager: FileManager = .default
    ) throws -> TyperetFTConfiguration {
        guard let configURL, fileManager.fileExists(atPath: configURL.path) else {
            return TyperetFTConfiguration()
        }
        let data = try Data(contentsOf: configURL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TyperetFTError.invalidConfig("config.json must contain a JSON object")
        }
        let context = object["context"] as? [String: Any]
        let contextEnabled = (context?["enabled"] as? Bool) ?? true
        let screenTerms = object["screen_terms"] as? [String: Any]
        let screenTermsEnabled = (screenTerms?["enabled"] as? Bool) ?? false
        let screenTermsDebugLog = (screenTerms?["debug_log"] as? Bool) ?? false
        let autoChunk = object["auto_chunk"] as? [String: Any]
        let autoChunkEnabled = (autoChunk?["enabled"] as? Bool) ?? true
        let autoDictionary = object["auto_dictionary"] as? [String: Any]
        let autoDictionaryEnabled = (autoDictionary?["enabled"] as? Bool) ?? true
        let autoUpdate = object["auto_update"] as? [String: Any]
        let autoUpdateCheckEnabled = (autoUpdate?["enabled"] as? Bool) ?? true
        return TyperetFTConfiguration(
            contextEnabled: contextEnabled,
            screenTermsEnabled: screenTermsEnabled,
            screenTermsDebugLog: screenTermsDebugLog,
            autoChunkEnabled: autoChunkEnabled,
            autoDictionaryEnabled: autoDictionaryEnabled,
            autoUpdateCheckEnabled: autoUpdateCheckEnabled
        )
    }

    public func save(
        configURL: URL? = Self.defaultConfigURL(),
        fileManager: FileManager = .default
    ) throws {
        guard let configURL else {
            throw TyperetFTError.invalidConfig("config URL is unavailable")
        }
        let object: [String: Any] = [
            "schema_version": Self.schemaVersion,
            "context": ["enabled": contextEnabled],
            "screen_terms": [
                "enabled": screenTermsEnabled,
                "debug_log": screenTermsDebugLog
            ],
            "auto_chunk": ["enabled": autoChunkEnabled],
            "auto_dictionary": ["enabled": autoDictionaryEnabled],
            "auto_update": ["enabled": autoUpdateCheckEnabled]
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try Self.writePrivateFileAtomically(data, to: configURL, fileManager: fileManager)
    }

    /// Writes via a 0600 temp file in the already-0700 config directory and atomically
    /// replaces the destination, avoiding any window where the file is readable by others.
    private static func writePrivateFileAtomically(
        _ data: Data,
        to url: URL,
        fileManager: FileManager
    ) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        let tempURL = directory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)"
        )
        let fd = tempURL.path.withCString { path in
            open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        }
        guard fd >= 0 else {
            throw TyperetFTError.invalidConfig(
                "failed to create temporary config file: \(Self.posixErrorMessage())"
            )
        }
        var isClosed = false
        defer {
            if !isClosed {
                _ = close(fd)
            }
            try? fileManager.removeItem(at: tempURL)
        }
        guard fchmod(fd, 0o600) == 0 else {
            throw TyperetFTError.invalidConfig(
                "failed to set temporary config permissions: \(Self.posixErrorMessage())"
            )
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(
                    fd,
                    base.advanced(by: written),
                    rawBuffer.count - written
                )
                if result < 0 {
                    if errno == EINTR { continue }
                    throw TyperetFTError.invalidConfig(
                        "failed to write config file: \(Self.posixErrorMessage())"
                    )
                }
                written += result
            }
        }
        guard fsync(fd) == 0 else {
            throw TyperetFTError.invalidConfig(
                "failed to sync config file: \(Self.posixErrorMessage())"
            )
        }
        isClosed = true
        guard close(fd) == 0 else {
            throw TyperetFTError.invalidConfig(
                "failed to close config file: \(Self.posixErrorMessage())"
            )
        }
        let renamed = tempURL.path.withCString { tempPath in
            url.path.withCString { destPath in
                rename(tempPath, destPath)
            }
        }
        guard renamed == 0 else {
            throw TyperetFTError.invalidConfig(
                "failed to replace config file: \(Self.posixErrorMessage())"
            )
        }
    }

    private static func posixErrorMessage() -> String {
        String(cString: strerror(errno))
    }
}

public enum TyperetPrewarmResult: Equatable, Sendable {
    case warmed(cachedTokens: Int?)
    case skipped
    case unsupported
}

public struct TyperetFTClient: Sendable {
    /// Ephemeral per-process session identifier used only for Fly.io edge sticky KV-cache affinity.
    public static let sessionID = UUID().uuidString.lowercased()

    public var configuration: TyperetFTConfiguration
    public var session: URLSession

    public init(configuration: TyperetFTConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    public func convert(
        rawInput: String,
        editingContext: TyperetEditingContext? = nil,
        userDictionary: [TyperetUserDictionaryEntry] = []
    ) async throws -> String {
        let request = try makeURLRequest(
            rawInput: rawInput,
            editingContext: editingContext,
            userDictionary: userDictionary
        )
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TyperetFTError.invalidResponse("typeret FT response was not HTTP")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let retryAfter = Self.parseRetryAfterSeconds(
                from: httpResponse.value(forHTTPHeaderField: "Retry-After")
            )
            throw TyperetFTError.httpStatus(
                httpResponse.statusCode,
                body,
                retryAfterSeconds: retryAfter
            )
        }
        return try Self.parseConversionResult(from: data)
    }

    public func prewarm(
        editingContext: TyperetEditingContext?,
        force: Bool = false
    ) async throws -> TyperetPrewarmResult {
        let request = try makePrewarmURLRequest(
            editingContext: editingContext,
            force: force
        )
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TyperetFTError.invalidResponse("typeret FT prewarm response was not HTTP")
        }
        switch httpResponse.statusCode {
        case 204:
            return .skipped
        case 404, 405:
            return .unsupported
        case 200..<300:
            let cachedTokens = Self.parsePrewarmCachedTokens(from: data)
            return .warmed(cachedTokens: cachedTokens)
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            let retryAfter = Self.parseRetryAfterSeconds(
                from: httpResponse.value(forHTTPHeaderField: "Retry-After")
            )
            throw TyperetFTError.httpStatus(
                httpResponse.statusCode,
                body,
                retryAfterSeconds: retryAfter
            )
        }
    }

    private func applyTransportHeaders(to request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.sessionID, forHTTPHeaderField: "X-Typeret-Session")
    }

    private func cloudContext(_ context: TyperetEditingContext?) -> [String: Any]? {
        // A prewarmed composition can outlive the settings used to collect it.
        guard configuration.contextEnabled else { return nil }
        return context?.ftServerJSONObject(includeScreenTerms: configuration.screenTermsEnabled)
    }

    public func makeURLRequest(
        rawInput: String,
        editingContext: TyperetEditingContext? = nil,
        userDictionary: [TyperetUserDictionaryEntry] = []
    ) throws -> URLRequest {
        let endpoint = configuration.effectiveBaseURL.appendingPathComponent("convert")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        applyTransportHeaders(to: &request)
        var body: [String: Any] = ["raw_input": rawInput]
        if let contextObject = cloudContext(editingContext) {
            body["editing_context"] = contextObject
        }
        if let dictPayload = Self.userDictionaryPayload(from: userDictionary, forRawInput: rawInput) {
            body["user_dictionary"] = dictPayload
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return request
    }

    public func makePrewarmURLRequest(
        editingContext: TyperetEditingContext?,
        force: Bool = false
    ) throws -> URLRequest {
        let endpoint = configuration.effectiveBaseURL.appendingPathComponent("prewarm")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 3
        applyTransportHeaders(to: &request)
        var body: [String: Any] = [:]
        if let contextObject = cloudContext(editingContext) {
            body["editing_context"] = contextObject
        }
        if force {
            body["force"] = true
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return request
    }

    public static let maxDictionaryPayloadEntries = 256
    public static let maxDictionaryPayloadBytes = 20_000

    private static func userDictionaryPayload(
        from entries: [TyperetUserDictionaryEntry],
        forRawInput rawInput: String
    ) -> [[String: Any]]? {
        let matched = TyperetCloudDictionary.matches(entries, rawInput: rawInput)
        guard !matched.isEmpty else { return nil }
        var payload: [[String: Any]] = []
        payload.reserveCapacity(min(matched.count, Self.maxDictionaryPayloadEntries))
        var serializedBytes = 2 // "[]"
        for entry in matched {
            if payload.count >= Self.maxDictionaryPayloadEntries {
                break
            }
            let entryObject = entry.apiPayloadObject
            guard let entryData = try? JSONSerialization.data(withJSONObject: entryObject, options: []) else {
                continue
            }
            let commaBytes = payload.isEmpty ? 0 : 1
            let entryBytes = entryData.count + commaBytes
            if serializedBytes + entryBytes > Self.maxDictionaryPayloadBytes {
                continue
            }
            serializedBytes += entryBytes
            payload.append(entryObject)
        }
        return payload.isEmpty ? nil : payload
    }

    public static func parseRetryAfterSeconds(
        from headerValue: String?,
        now: Date = Date()
    ) -> Int? {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        if let seconds = Int(raw), seconds >= 0 {
            return seconds
        }
        if let doubleSeconds = Double(raw), doubleSeconds.isFinite, doubleSeconds >= 0 {
            return Int(ceil(doubleSeconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                let delta = Int(ceil(date.timeIntervalSince(now)))
                return max(0, delta)
            }
        }
        return nil
    }

    public static func parsePrewarmCachedTokens(from data: Data) -> Int? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object["cached_tokens"] as? Int
    }

    public static func parseConversionResult(from data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TyperetFTError.invalidResponse("typeret FT response must be a JSON object")
        }
        let rawText = (object["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawText, !rawText.isEmpty {
            return rawText
        }
        if let candidates = object["candidates"] as? [String] {
            for candidate in candidates {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        throw TyperetFTError.invalidResponse("typeret FT response did not contain non-empty text")
    }
}
