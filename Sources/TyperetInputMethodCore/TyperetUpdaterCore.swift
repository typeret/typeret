import Darwin
import Foundation

public enum TyperetUpdateError: Error, Equatable, LocalizedError, Sendable {
    case invalidManifest(String)
    case disallowedURL(String)
    case downloadFailed(String)
    case fileSizeMismatch(expected: Int64, actual: Int64)
    case fileTooLarge(limit: Int64, actual: Int64)
    case checksumMismatch(expected: String, actual: String)
    case invalidSignature(String)
    case notarizationRequired(String)
    case packageMetadataMismatch(String)
    case installerLaunchFailed(String)
    case stateWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidManifest(let detail):
            return "アップデート情報の形式が正しくありません: \(detail)"
        case .disallowedURL(let detail):
            return "許可されていないアップデート URL です: \(detail)"
        case .downloadFailed(let detail):
            return "アップデートのダウンロードに失敗しました: \(detail)"
        case .fileSizeMismatch(let expected, let actual):
            return "ダウンロードしたファイルサイズが一致しません（期待: \(expected) bytes, 実際: \(actual) bytes）"
        case .fileTooLarge(let limit, let actual):
            return "ダウンロードサイズが上限を超えています（上限: \(limit) bytes, 実際: \(actual) bytes）"
        case .checksumMismatch:
            return "ダウンロードしたパッケージの SHA-256 検証に失敗しました。"
        case .invalidSignature(let detail):
            return "パッケージの署名検証に失敗しました: \(detail)"
        case .notarizationRequired(let detail):
            return "パッケージの公証（Notarization）検証に失敗しました: \(detail)"
        case .packageMetadataMismatch(let detail):
            return "パッケージ内部のバージョン情報が一致しません: \(detail)"
        case .installerLaunchFailed(let detail):
            return "インストーラを起動できませんでした: \(detail)"
        case .stateWriteFailed(let detail):
            return "アップデート状態の保存に失敗しました: \(detail)"
        }
    }
}

public struct TyperetNumericVersion: Equatable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public let components: [UInt64]

    public init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else {
            return nil
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 8 else {
            return nil
        }
        var parsed: [UInt64] = []
        parsed.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = UInt64(part)
            else {
                return nil
            }
            parsed.append(number)
        }
        self.rawValue = trimmed
        self.components = parsed
    }

    public var description: String {
        rawValue
    }

    public static func == (lhs: TyperetNumericVersion, rhs: TyperetNumericVersion) -> Bool {
        compare(lhs, rhs) == .orderedSame
    }

    public static func < (lhs: TyperetNumericVersion, rhs: TyperetNumericVersion) -> Bool {
        compare(lhs, rhs) == .orderedAscending
    }

    public func hash(into hasher: inout Hasher) {
        var normalized = components
        while normalized.count > 1, normalized.last == 0 {
            normalized.removeLast()
        }
        hasher.combine(normalized)
    }

    private static func compare(_ lhs: TyperetNumericVersion, _ rhs: TyperetNumericVersion) -> ComparisonResult {
        let maxCount = max(lhs.components.count, rhs.components.count)
        for index in 0..<maxCount {
            let l = index < lhs.components.count ? lhs.components[index] : 0
            let r = index < rhs.components.count ? rhs.components[index] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }
}

public struct TyperetAppVersion: Equatable, Comparable, Hashable, Sendable {
    public let shortVersion: TyperetNumericVersion
    public let build: TyperetNumericVersion

    public init(shortVersion: TyperetNumericVersion, build: TyperetNumericVersion) {
        self.shortVersion = shortVersion
        self.build = build
    }

    public init?(shortVersion: String, build: String) {
        guard let short = TyperetNumericVersion(shortVersion),
              let parsedBuild = TyperetNumericVersion(build)
        else {
            return nil
        }
        self.shortVersion = short
        self.build = parsedBuild
    }

    public var displayVersion: String {
        "v\(shortVersion.rawValue)"
    }

    public static func < (lhs: TyperetAppVersion, rhs: TyperetAppVersion) -> Bool {
        if lhs.shortVersion != rhs.shortVersion {
            return lhs.shortVersion < rhs.shortVersion
        }
        return lhs.build < rhs.build
    }
}

public enum TyperetUpdateDownloadPolicy {
    public static let manifestHost = "typeret.app"
    public static let allowedGitHubDownloadPrefixes = [
        "/typeret/typeret/releases/download/",
        "/typeret/typeret/releases/latest/download/"
    ]
    public static let allowedGitHubRedirectHosts: Set<String> = [
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    public static func isAllowedManifestURL(_ url: URL) -> Bool {
        guard isSafeHTTPSURL(url),
              let host = url.host?.lowercased(),
              host == manifestHost
        else {
            return false
        }
        return url.path.hasPrefix("/updates/")
    }

    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard isSafeHTTPSURL(url),
              let host = url.host?.lowercased()
        else {
            return false
        }
        if host == manifestHost {
            return url.path.hasPrefix("/downloads/") || url.path.hasPrefix("/updates/")
        }
        if host == "github.com" {
            return allowedGitHubDownloadPrefixes.contains(where: { url.path.hasPrefix($0) })
        }
        if allowedGitHubRedirectHosts.contains(host) {
            return true
        }
        return false
    }

    public static func isAllowedReleaseNotesURL(_ url: URL) -> Bool {
        guard isSafeHTTPSURL(url),
              let host = url.host?.lowercased()
        else {
            return false
        }
        if host == manifestHost {
            return true
        }
        if host == "github.com" {
            return url.path.hasPrefix("/typeret/typeret/")
        }
        return false
    }

    private static func isSafeHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host,
              !host.isEmpty
        else {
            return false
        }
        if let port = url.port, port != 443 {
            return false
        }
        return true
    }
}

public struct TyperetUpdateManifest: Equatable, Sendable {
    public static let supportedSchemaVersion = 1
    public static let maxReleaseNotesLength = 4000

    public let schemaVersion: Int
    public let version: String
    public let build: String
    public let minMacOS: String
    public let publishedAt: String?
    public let downloadURL: URL
    public let sha256: String
    public let size: Int64?
    public let releaseNotes: String?
    public let releaseNotesURL: URL?

    public let appVersion: TyperetAppVersion
    public let minMacOSVersion: TyperetNumericVersion

    public init(
        schemaVersion: Int = supportedSchemaVersion,
        version: String,
        build: String,
        minMacOS: String,
        publishedAt: String? = nil,
        downloadURL: URL,
        sha256: String,
        size: Int64? = nil,
        releaseNotes: String? = nil,
        releaseNotesURL: URL? = nil
    ) throws {
        guard schemaVersion == Self.supportedSchemaVersion else {
            throw TyperetUpdateError.invalidManifest("unsupported schema_version: \(schemaVersion)")
        }
        guard let appVersion = TyperetAppVersion(shortVersion: version, build: build) else {
            throw TyperetUpdateError.invalidManifest("invalid version or build: \(version) (\(build))")
        }
        guard let minMacOSVersion = TyperetNumericVersion(minMacOS) else {
            throw TyperetUpdateError.invalidManifest("invalid min_macos: \(minMacOS)")
        }
        guard TyperetUpdateDownloadPolicy.isAllowedDownloadURL(downloadURL) else {
            throw TyperetUpdateError.disallowedURL(downloadURL.absoluteString)
        }
        let normalizedSHA256 = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedSHA256.count == 64,
              normalizedSHA256.unicodeScalars.allSatisfy({ scalar in
                  (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
              })
        else {
            throw TyperetUpdateError.invalidManifest("sha256 must be a 64-character hex digest")
        }
        if let size {
            guard size > 0, size <= TyperetUpdaterCore.maxPackageSizeBytes else {
                throw TyperetUpdateError.invalidManifest("size out of allowed bounds: \(size)")
            }
        }
        if let releaseNotesURL, !TyperetUpdateDownloadPolicy.isAllowedReleaseNotesURL(releaseNotesURL) {
            throw TyperetUpdateError.disallowedURL(releaseNotesURL.absoluteString)
        }
        let cleanedNotes: String?
        if let releaseNotes {
            let trimmed = releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                cleanedNotes = nil
            } else {
                cleanedNotes = String(trimmed.prefix(Self.maxReleaseNotesLength))
            }
        } else {
            cleanedNotes = nil
        }

        self.schemaVersion = schemaVersion
        self.version = appVersion.shortVersion.rawValue
        self.build = appVersion.build.rawValue
        self.minMacOS = minMacOSVersion.rawValue
        self.publishedAt = publishedAt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.downloadURL = downloadURL
        self.sha256 = normalizedSHA256
        self.size = size
        self.releaseNotes = cleanedNotes
        self.releaseNotesURL = releaseNotesURL
        self.appVersion = appVersion
        self.minMacOSVersion = minMacOSVersion
    }

    public var safePackageFilename: String {
        "TyperetInputMethod-\(version).pkg"
    }

    public var singleLineReleaseNotesSummary: String? {
        guard let releaseNotes else { return nil }
        for line in releaseNotes.split(whereSeparator: \.isNewline) {
            let cleaned = line
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return String(cleaned.prefix(120))
            }
        }
        return nil
    }

    public static func parse(data: Data) throws -> TyperetUpdateManifest {
        guard !data.isEmpty, data.count <= TyperetUpdaterCore.maxManifestSizeBytes else {
            throw TyperetUpdateError.invalidManifest("manifest payload size invalid (\(data.count) bytes)")
        }
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TyperetUpdateError.invalidManifest("JSON parse error: \(error.localizedDescription)")
        }
        guard let dict = jsonObject as? [String: Any] else {
            throw TyperetUpdateError.invalidManifest("manifest root must be a JSON object")
        }
        guard let schemaVersion = dict["schema_version"] as? Int else {
            throw TyperetUpdateError.invalidManifest("missing integer schema_version")
        }
        guard let version = dict["version"] as? String else {
            throw TyperetUpdateError.invalidManifest("missing string version")
        }
        guard let build = dict["build"] as? String else {
            throw TyperetUpdateError.invalidManifest("missing string build")
        }
        guard let minMacOS = dict["min_macos"] as? String else {
            throw TyperetUpdateError.invalidManifest("missing string min_macos")
        }
        guard let urlString = dict["url"] as? String,
              let downloadURL = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            throw TyperetUpdateError.invalidManifest("missing or malformed url")
        }
        guard let sha256 = dict["sha256"] as? String else {
            throw TyperetUpdateError.invalidManifest("missing string sha256")
        }

        let size: Int64?
        if let rawSize = dict["size"], !(rawSize is NSNull) {
            if let number = rawSize as? NSNumber {
                size = number.int64Value
            } else {
                throw TyperetUpdateError.invalidManifest("size must be an integer")
            }
        } else {
            size = nil
        }

        let publishedAt = dict["published_at"] as? String
        let releaseNotes = dict["release_notes"] as? String
        let releaseNotesURL: URL?
        if let rawNotesURL = dict["release_notes_url"] as? String {
            let trimmed = rawNotesURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                releaseNotesURL = nil
            } else if let parsed = URL(string: trimmed) {
                releaseNotesURL = parsed
            } else {
                throw TyperetUpdateError.invalidManifest("malformed release_notes_url")
            }
        } else {
            releaseNotesURL = nil
        }

        return try TyperetUpdateManifest(
            schemaVersion: schemaVersion,
            version: version,
            build: build,
            minMacOS: minMacOS,
            publishedAt: publishedAt,
            downloadURL: downloadURL,
            sha256: sha256,
            size: size,
            releaseNotes: releaseNotes,
            releaseNotesURL: releaseNotesURL
        )
    }
}

public struct TyperetUpdateState: Equatable, Sendable {
    public static let schemaVersion = 1

    public var lastCheckedAt: Date?
    public var skippedVersion: String?
    public var skippedBuild: String?
    public var notifiedBannerVersion: String?
    public var notifiedBannerBuild: String?

    public init(
        lastCheckedAt: Date? = nil,
        skippedVersion: String? = nil,
        skippedBuild: String? = nil,
        notifiedBannerVersion: String? = nil,
        notifiedBannerBuild: String? = nil
    ) {
        self.lastCheckedAt = lastCheckedAt
        self.skippedVersion = skippedVersion
        self.skippedBuild = skippedBuild
        self.notifiedBannerVersion = notifiedBannerVersion
        self.notifiedBannerBuild = notifiedBannerBuild
    }

    public static func defaultStateURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/typeret", isDirectory: true)
            .appendingPathComponent("update-state.json")
    }

    public func isSkipped(_ manifest: TyperetUpdateManifest) -> Bool {
        skippedVersion == manifest.version && skippedBuild == manifest.build
    }

    public mutating func markSkipped(_ manifest: TyperetUpdateManifest) {
        skippedVersion = manifest.version
        skippedBuild = manifest.build
    }

    public func hasNotifiedBanner(for manifest: TyperetUpdateManifest) -> Bool {
        notifiedBannerVersion == manifest.version && notifiedBannerBuild == manifest.build
    }

    public mutating func markBannerNotified(for manifest: TyperetUpdateManifest) {
        notifiedBannerVersion = manifest.version
        notifiedBannerBuild = manifest.build
    }

    public func shouldAutoCheck(
        now: Date = Date(),
        interval: TimeInterval = TyperetUpdaterCore.defaultCheckInterval
    ) -> Bool {
        guard let lastCheckedAt else {
            return true
        }
        return now.timeIntervalSince(lastCheckedAt) >= interval
    }

    public static func load(
        stateURL: URL = Self.defaultStateURL(),
        fileManager: FileManager = .default
    ) -> TyperetUpdateState {
        guard fileManager.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return TyperetUpdateState()
        }
        let lastCheckedAt: Date?
        if let epoch = (dict["last_checked_at_epoch"] as? NSNumber)?.doubleValue {
            lastCheckedAt = Date(timeIntervalSince1970: epoch)
        } else {
            lastCheckedAt = nil
        }
        return TyperetUpdateState(
            lastCheckedAt: lastCheckedAt,
            skippedVersion: dict["skipped_version"] as? String,
            skippedBuild: dict["skipped_build"] as? String,
            notifiedBannerVersion: dict["notified_banner_version"] as? String,
            notifiedBannerBuild: dict["notified_banner_build"] as? String
        )
    }

    public func save(
        stateURL: URL = Self.defaultStateURL(),
        fileManager: FileManager = .default
    ) throws {
        var object: [String: Any] = [
            "schema_version": Self.schemaVersion
        ]
        if let lastCheckedAt {
            object["last_checked_at_epoch"] = lastCheckedAt.timeIntervalSince1970
        }
        if let skippedVersion, let skippedBuild {
            object["skipped_version"] = skippedVersion
            object["skipped_build"] = skippedBuild
        }
        if let notifiedBannerVersion, let notifiedBannerBuild {
            object["notified_banner_version"] = notifiedBannerVersion
            object["notified_banner_build"] = notifiedBannerBuild
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try Self.writePrivateFileAtomically(data, to: stateURL, fileManager: fileManager)
    }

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
            throw TyperetUpdateError.stateWriteFailed("failed to open temp file")
        }
        var isClosed = false
        defer {
            if !isClosed {
                _ = close(fd)
            }
            try? fileManager.removeItem(at: tempURL)
        }
        guard fchmod(fd, 0o600) == 0 else {
            throw TyperetUpdateError.stateWriteFailed("failed to set 0600 permissions")
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw TyperetUpdateError.stateWriteFailed("write failed with errno \(errno)")
                }
                written += result
            }
        }
        _ = fsync(fd)
        guard close(fd) == 0 else {
            isClosed = true
            throw TyperetUpdateError.stateWriteFailed("close failed")
        }
        isClosed = true
        if rename(tempURL.path, url.path) != 0 {
            throw TyperetUpdateError.stateWriteFailed("atomic rename failed")
        }
    }
}

public enum TyperetUpdateDecision: Equatable, Sendable {
    case upToDate
    case updateAvailable(manifest: TyperetUpdateManifest, shouldPresentBanner: Bool)
    case skipped(manifest: TyperetUpdateManifest)
    case unsupportedOS(manifest: TyperetUpdateManifest)
}

public enum TyperetUpdaterCore {
    public static let defaultManifestURL = URL(string: "https://typeret.app/updates/macos/latest.json")!
    public static let expectedPackageIdentifier = "app.typeret.inputmethod.typeret"
    public static let expectedDeveloperTeamID = "KC79NZSUM4"
    public static let defaultCheckInterval: TimeInterval = 24 * 60 * 60
    public static let maxPackageSizeBytes: Int64 = 512 * 1024 * 1024
    public static let maxManifestSizeBytes: Int = 256 * 1024

    public static func osVersion(from version: OperatingSystemVersion) -> TyperetNumericVersion {
        let raw = "\(max(0, version.majorVersion)).\(max(0, version.minorVersion)).\(max(0, version.patchVersion))"
        return TyperetNumericVersion(raw) ?? TyperetNumericVersion("0.0.0")!
    }

    public static func evaluate(
        manifest: TyperetUpdateManifest,
        currentVersion: TyperetAppVersion,
        currentOSVersion: TyperetNumericVersion,
        state: TyperetUpdateState,
        manual: Bool
    ) -> TyperetUpdateDecision {
        guard manifest.appVersion > currentVersion else {
            return .upToDate
        }
        guard currentOSVersion >= manifest.minMacOSVersion else {
            return .unsupportedOS(manifest: manifest)
        }
        if !manual, state.isSkipped(manifest) {
            return .skipped(manifest: manifest)
        }
        let shouldPresentBanner = !manual && !state.hasNotifiedBanner(for: manifest)
        return .updateAvailable(manifest: manifest, shouldPresentBanner: shouldPresentBanner)
    }

    /// Validates `/usr/sbin/pkgutil --check-signature <pkg>` output against the
    /// expected Apple Developer ID Installer Team ID and certificate chain.
    public static func verifyPkgutilSignatureOutput(
        _ output: String,
        exitCode: Int32,
        expectedTeamID: String = expectedDeveloperTeamID
    ) -> Result<Void, TyperetUpdateError> {
        guard exitCode == 0 else {
            return .failure(.invalidSignature("pkgutil exited with status \(exitCode)"))
        }
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        let hasDistributionStatus = lines.contains { line in
            line.hasPrefix("Status:") && line.contains("signed by a developer certificate issued by Apple for distribution")
        }
        guard hasDistributionStatus else {
            return .failure(.invalidSignature("Apple 配布用の Developer ID Installer 署名ではありません"))
        }

        let teamMarker = "(\(expectedTeamID))"
        let hasDeveloperLeaf = lines.contains { line in
            line.contains("Developer ID Installer:") && line.hasSuffix(teamMarker)
        }
        guard hasDeveloperLeaf else {
            return .failure(.invalidSignature("署名者の Team ID が期待値（\(expectedTeamID)）と一致しません"))
        }

        let hasIntermediate = lines.contains { $0.contains("Developer ID Certification Authority") }
        let hasRoot = lines.contains { $0.contains("Apple Root CA") }
        guard hasIntermediate && hasRoot else {
            return .failure(.invalidSignature("Apple の証明書チェーンを確認できませんでした"))
        }
        return .success(())
    }

    /// Validates `/usr/sbin/spctl --assess -vv --type install <pkg>` output so
    /// only Gatekeeper-accepted, Apple-notarized packages can be opened.
    public static func verifySpctlAssessmentOutput(
        _ output: String,
        exitCode: Int32
    ) -> Result<Void, TyperetUpdateError> {
        guard exitCode == 0 else {
            return .failure(.notarizationRequired("spctl exited with status \(exitCode)"))
        }
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let hasAccepted = lines.contains { $0 == "accepted" || $0.hasSuffix(": accepted") }
        guard hasAccepted else {
            return .failure(.notarizationRequired("Gatekeeper に承認されていません"))
        }
        let hasSecurityOverride = lines.contains { $0.hasPrefix("override=") }
        guard !hasSecurityOverride else {
            return .failure(.notarizationRequired("Gatekeeper が無効化されているため公証検証を完了できませんでした"))
        }
        let hasExactNotarizedSource = lines.contains { $0 == "source=notarized developer id" }
        guard hasExactNotarizedSource else {
            return .failure(.notarizationRequired("Apple の公証（Notarized Developer ID）を確認できませんでした"))
        }
        return .success(())
    }

    /// Validates the `Distribution` XML extracted from inside the signed `.pkg`
    /// so a compromised manifest cannot replay an older signed `.pkg` under a
    /// higher version or build number.
    public static func verifyDistributionXML(
        _ xmlData: Data,
        expectedPackageIdentifier: String = expectedPackageIdentifier,
        expectedVersion: String,
        expectedBuild: String
    ) -> Result<Void, TyperetUpdateError> {
        let parser = TyperetDistributionPkgRefParser()
        guard parser.parse(data: xmlData) else {
            return .failure(.packageMetadataMismatch("Distribution XML を解析できませんでした"))
        }
        guard let expectedVersionNum = TyperetNumericVersion(expectedVersion),
              let expectedBuildNum = TyperetNumericVersion(expectedBuild)
        else {
            return .failure(.packageMetadataMismatch("期待バージョン形式が不正です: \(expectedVersion) (\(expectedBuild))"))
        }

        let matchingPkgRefVersions = parser.pkgRefs
            .filter { $0.id == expectedPackageIdentifier }
            .compactMap(\.version)
            .filter { !$0.isEmpty }
        guard !matchingPkgRefVersions.isEmpty else {
            return .failure(.packageMetadataMismatch("パッケージ識別子 \(expectedPackageIdentifier) が見つかりません"))
        }
        let allPkgRefsMatch = matchingPkgRefVersions.allSatisfy { raw in
            guard let parsed = TyperetNumericVersion(raw) else { return false }
            return parsed == expectedVersionNum
        }
        guard allPkgRefsMatch else {
            return .failure(.packageMetadataMismatch("pkg 内バージョン \(matchingPkgRefVersions.joined(separator: ", ")) がマニフェストの \(expectedVersion) と一致しません"))
        }

        let matchingBundles = parser.bundles.filter { $0.id == expectedPackageIdentifier }
        guard !matchingBundles.isEmpty else {
            return .failure(.packageMetadataMismatch("Distribution に bundle バージョン情報（\(expectedPackageIdentifier)）がありません"))
        }
        let allBundlesMatch = matchingBundles.allSatisfy { bundle in
            guard let shortRaw = bundle.shortVersion,
                  let buildRaw = bundle.buildVersion,
                  let shortNum = TyperetNumericVersion(shortRaw),
                  let buildNum = TyperetNumericVersion(buildRaw)
            else {
                return false
            }
            return shortNum == expectedVersionNum && buildNum == expectedBuildNum
        }
        guard allBundlesMatch else {
            return .failure(.packageMetadataMismatch("pkg 内の bundle バージョン/ビルド番号がマニフェスト（\(expectedVersion) / \(expectedBuild)）と一致しません"))
        }
        return .success(())
    }
}

private final class TyperetDistributionPkgRefParser: NSObject, XMLParserDelegate {
    struct PkgRef {
        let id: String
        let version: String?
    }

    struct BundleRef {
        let id: String
        let shortVersion: String?
        let buildVersion: String?
    }

    var pkgRefs: [PkgRef] = []
    var bundles: [BundleRef] = []

    func parse(data: Data) -> Bool {
        pkgRefs.removeAll()
        bundles.removeAll()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        return parser.parse()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "pkg-ref",
           let id = attributeDict["id"],
           !id.isEmpty {
            pkgRefs.append(PkgRef(id: id, version: attributeDict["version"]))
        } else if elementName == "bundle",
                  let id = attributeDict["id"],
                  !id.isEmpty {
            bundles.append(
                BundleRef(
                    id: id,
                    shortVersion: attributeDict["CFBundleShortVersionString"],
                    buildVersion: attributeDict["CFBundleVersion"]
                )
            )
        }
    }
}
