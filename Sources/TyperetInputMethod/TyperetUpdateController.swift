import AppKit
import CryptoKit
import Darwin
import Foundation
import TyperetInputMethodCore

@MainActor
final class TyperetUpdateController {
    static let shared = TyperetUpdateController()
    static let stateDidChangeNotification = Notification.Name("TyperetUpdateControllerStateDidChange")

    enum State: Equatable {
        case idle
        case checking(manual: Bool)
        case upToDate(checkedAt: Date)
        case available(TyperetUpdateManifest)
        case downloading(TyperetUpdateManifest, progress: Double?)
        case verifying(TyperetUpdateManifest)
        case installerOpened(TyperetUpdateManifest, packageURL: URL)
        case unsupportedOS(TyperetUpdateManifest)
        case failed(String)
    }

    nonisolated private static let installerAppURL = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app", isDirectory: true)
    nonisolated private static let initialAutoCheckDelaySeconds: TimeInterval = 15.0
    nonisolated private static let schedulerTickIntervalSeconds: TimeInterval = 6 * 60 * 60
    nonisolated private static let manifestFetchTimeoutSeconds: TimeInterval = 15.0
    nonisolated private static let packageDownloadTimeoutSeconds: TimeInterval = 300.0

    private(set) var state: State = .idle {
        didSet {
            if state != oldValue {
                NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
            }
        }
    }

    var availableManifest: TyperetUpdateManifest? {
        switch state {
        case .available(let manifest),
             .downloading(let manifest, _),
             .verifying(let manifest),
             .installerOpened(let manifest, _):
            return manifest
        default:
            return nil
        }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .verifying:
            return true
        default:
            return false
        }
    }

    var currentAppVersion: TyperetAppVersion {
        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        return TyperetAppVersion(shortVersion: shortVersion, build: build)
            ?? TyperetAppVersion(shortVersion: "0.0.0", build: "0")!
    }

    var isDevelopmentBuild: Bool {
        #if DEBUG || TYPERET_DEV_BUILD
        return true
        #else
        return (Bundle.main.object(forInfoDictionaryKey: "TyperetDevelopmentBuild") as? Bool) == true
        #endif
    }

    private var initialCheckTimer: Timer?
    private var periodicCheckTimer: Timer?
    private var configObserver: NSObjectProtocol?
    private var checkTask: Task<Void, Never>?
    private var activeDownloader: TyperetPackageDownloader?
    private var activeDownloadID: UUID?

    private init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: TyperetFTConfiguration.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSchedulerFromConfiguration()
            }
        }
    }

    func startBackgroundSchedulerIfNeeded() {
        guard !isDevelopmentBuild else {
            TyperetLogger.shared.info(
                event: "update.scheduler_skipped",
                component: "updater",
                data: ["reason": "development_build"]
            )
            return
        }
        refreshSchedulerFromConfiguration()
    }

    func stop() {
        initialCheckTimer?.invalidate()
        initialCheckTimer = nil
        periodicCheckTimer?.invalidate()
        periodicCheckTimer = nil
        checkTask?.cancel()
        checkTask = nil
        activeDownloadID = nil
        activeDownloader?.cancel()
        activeDownloader = nil
    }

    private func refreshSchedulerFromConfiguration() {
        guard !isDevelopmentBuild else { return }
        let configuration = (try? TyperetFTConfiguration.load()) ?? TyperetFTConfiguration()
        guard configuration.autoUpdateCheckEnabled else {
            initialCheckTimer?.invalidate()
            initialCheckTimer = nil
            periodicCheckTimer?.invalidate()
            periodicCheckTimer = nil
            return
        }

        if initialCheckTimer == nil && periodicCheckTimer == nil {
            initialCheckTimer = Timer.scheduledTimer(
                withTimeInterval: Self.initialAutoCheckDelaySeconds,
                repeats: false
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.initialCheckTimer = nil
                    self?.runAutoCheckIfDue()
                }
            }
        }

        if periodicCheckTimer == nil {
            periodicCheckTimer = Timer.scheduledTimer(
                withTimeInterval: Self.schedulerTickIntervalSeconds,
                repeats: true
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.runAutoCheckIfDue()
                }
            }
        }
    }

    private func runAutoCheckIfDue() {
        let configuration = (try? TyperetFTConfiguration.load()) ?? TyperetFTConfiguration()
        guard configuration.autoUpdateCheckEnabled, !isBusy else {
            return
        }
        let persisted = TyperetUpdateState.load()
        guard persisted.shouldAutoCheck(now: Date()) else {
            return
        }
        checkForUpdates(manual: false)
    }

    func checkForUpdates(manual: Bool) {
        if case .downloading = state { return }
        if case .verifying = state { return }
        if case .checking = state { return }

        let manifestURL = TyperetUpdaterCore.defaultManifestURL
        guard TyperetUpdateDownloadPolicy.isAllowedManifestURL(manifestURL) else {
            if manual {
                state = .failed(TyperetUpdateError.disallowedURL(manifestURL.absoluteString).localizedDescription)
            }
            return
        }

        state = .checking(manual: manual)
        let currentVersion = self.currentAppVersion
        let currentOSVersion = TyperetUpdaterCore.osVersion(from: ProcessInfo.processInfo.operatingSystemVersion)

        checkTask?.cancel()
        checkTask = Task { [weak self] in
            let fetchResult = await Self.fetchManifest(from: manifestURL)
            guard let self, !Task.isCancelled else { return }
            self.handleManifestFetchResult(
                fetchResult,
                currentVersion: currentVersion,
                currentOSVersion: currentOSVersion,
                manual: manual
            )
        }
    }

    func skipUpdate(_ manifest: TyperetUpdateManifest) {
        var persisted = TyperetUpdateState.load()
        persisted.markSkipped(manifest)
        persisted.markBannerNotified(for: manifest)
        try? persisted.save()
        TyperetUpdateBannerController.shared.dismissIfShowing(matching: manifest)
        if availableManifest == manifest {
            state = .idle
        }
        TyperetLogger.shared.info(
            event: "update.skipped",
            component: "updater",
            data: ["version": manifest.version, "build": manifest.build]
        )
    }

    func markBannerPresented(for manifest: TyperetUpdateManifest) {
        var persisted = TyperetUpdateState.load()
        persisted.markBannerNotified(for: manifest)
        try? persisted.save()
    }

    func downloadAndOpenInstaller(for manifest: TyperetUpdateManifest) {
        guard !isBusy else { return }
        guard TyperetUpdateDownloadPolicy.isAllowedDownloadURL(manifest.downloadURL) else {
            state = .failed(TyperetUpdateError.disallowedURL(manifest.downloadURL.absoluteString).localizedDescription)
            return
        }

        TyperetUpdateBannerController.shared.dismissIfShowing()
        let downloadID = UUID()
        activeDownloadID = downloadID
        state = .downloading(manifest, progress: 0)
        TyperetLogger.shared.info(
            event: "update.download_started",
            component: "updater",
            data: ["version": manifest.version, "build": manifest.build]
        )

        let downloader = TyperetPackageDownloader(
            manifest: manifest,
            timeout: Self.packageDownloadTimeoutSeconds,
            onProgress: { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.activeDownloadID == downloadID else { return }
                    if case .downloading(let current, _) = self.state, current == manifest {
                        self.state = .downloading(manifest, progress: fraction)
                    }
                }
            },
            onCompletion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else {
                        if case .success(let stagedURL) = result {
                            try? FileManager.default.removeItem(at: stagedURL)
                        }
                        return
                    }
                    guard self.activeDownloadID == downloadID else {
                        if case .success(let stagedURL) = result {
                            try? FileManager.default.removeItem(at: stagedURL)
                        }
                        return
                    }
                    self.activeDownloader = nil
                    switch result {
                    case .failure(let error):
                        self.activeDownloadID = nil
                        if case .downloadFailed(let detail) = error, detail == "cancelled" {
                            self.state = .available(manifest)
                        } else {
                            TyperetLogger.shared.error(
                                event: "update.download_failed",
                                component: "updater",
                                data: ["version": manifest.version, "error": error.localizedDescription]
                            )
                            self.state = .failed(error.localizedDescription)
                        }
                    case .success(let stagedPackageURL):
                        self.verifyAndOpenInstaller(
                            manifest: manifest,
                            stagedPackageURL: stagedPackageURL,
                            operationID: downloadID
                        )
                    }
                }
            }
        )
        activeDownloader = downloader
        downloader.start()
    }

    func reopenInstallerOrRedownload(manifest: TyperetUpdateManifest, packageURL: URL) {
        guard !isBusy else { return }
        if FileManager.default.fileExists(atPath: packageURL.path) {
            let operationID = UUID()
            activeDownloadID = operationID
            verifyAndOpenInstaller(
                manifest: manifest,
                stagedPackageURL: packageURL,
                operationID: operationID
            )
        } else {
            downloadAndOpenInstaller(for: manifest)
        }
    }

    func cancelDownload() {
        activeDownloadID = nil
        if let activeDownloader {
            self.activeDownloader = nil
            activeDownloader.cancel()
        }
        if case .downloading(let manifest, _) = state {
            state = .available(manifest)
        }
    }

    private func handleManifestFetchResult(
        _ result: Result<TyperetUpdateManifest, TyperetUpdateError>,
        currentVersion: TyperetAppVersion,
        currentOSVersion: TyperetNumericVersion,
        manual: Bool
    ) {
        switch result {
        case .failure(let error):
            TyperetLogger.shared.error(
                event: "update.check_failed",
                component: "updater",
                data: ["manual": manual, "error": error.localizedDescription]
            )
            if manual {
                state = .failed(error.localizedDescription)
            } else if case .checking = state {
                state = .idle
            }

        case .success(let manifest):
            let now = Date()
            var persisted = TyperetUpdateState.load()
            persisted.lastCheckedAt = now
            try? persisted.save()

            let decision = TyperetUpdaterCore.evaluate(
                manifest: manifest,
                currentVersion: currentVersion,
                currentOSVersion: currentOSVersion,
                state: persisted,
                manual: manual
            )

            switch decision {
            case .upToDate:
                state = .upToDate(checkedAt: now)
                TyperetLogger.shared.info(
                    event: "update.up_to_date",
                    component: "updater",
                    data: ["current_version": currentVersion.shortVersion.rawValue, "manual": manual]
                )

            case .unsupportedOS(let manifest):
                if manual {
                    state = .unsupportedOS(manifest)
                } else {
                    state = .idle
                }
                TyperetLogger.shared.info(
                    event: "update.unsupported_os",
                    component: "updater",
                    data: ["version": manifest.version, "min_macos": manifest.minMacOS]
                )

            case .skipped(let manifest):
                state = .idle
                TyperetLogger.shared.info(
                    event: "update.skipped_auto_check",
                    component: "updater",
                    data: ["version": manifest.version, "build": manifest.build]
                )

            case .updateAvailable(let manifest, let shouldPresentBanner):
                state = .available(manifest)
                TyperetLogger.shared.info(
                    event: "update.available",
                    component: "updater",
                    data: [
                        "version": manifest.version,
                        "build": manifest.build,
                        "manual": manual,
                        "banner": shouldPresentBanner
                    ]
                )
                if shouldPresentBanner {
                    TyperetUpdateBannerController.shared.enqueue(manifest)
                }
            }
        }
    }

    private func verifyAndOpenInstaller(
        manifest: TyperetUpdateManifest,
        stagedPackageURL: URL,
        operationID: UUID
    ) {
        state = .verifying(manifest)
        Task { [weak self] in
            let verificationResult = await Task.detached(priority: .userInitiated) {
                Self.verifyDownloadedPackage(at: stagedPackageURL, manifest: manifest)
            }.value

            guard let self, self.activeDownloadID == operationID else {
                try? FileManager.default.removeItem(at: stagedPackageURL)
                return
            }
            switch verificationResult {
            case .failure(let error):
                self.activeDownloadID = nil
                try? FileManager.default.removeItem(at: stagedPackageURL)
                TyperetLogger.shared.error(
                    event: "update.verification_failed",
                    component: "updater",
                    data: ["version": manifest.version, "error": error.localizedDescription]
                )
                self.state = .failed(error.localizedDescription)

            case .success:
                TyperetLogger.shared.info(
                    event: "update.verified",
                    component: "updater",
                    data: ["version": manifest.version, "build": manifest.build]
                )
                let openConfig = NSWorkspace.OpenConfiguration()
                openConfig.activates = true
                NSWorkspace.shared.open(
                    [stagedPackageURL],
                    withApplicationAt: Self.installerAppURL,
                    configuration: openConfig
                ) { [weak self] _, openError in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeDownloadID == operationID else { return }
                        self.activeDownloadID = nil
                        if let openError {
                            TyperetLogger.shared.error(
                                event: "update.installer_launch_failed",
                                component: "updater",
                                data: ["version": manifest.version, "error": openError.localizedDescription]
                            )
                            self.state = .failed(
                                TyperetUpdateError.installerLaunchFailed(openError.localizedDescription).localizedDescription
                            )
                        } else {
                            self.state = .installerOpened(manifest, packageURL: stagedPackageURL)
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func fetchManifest(from url: URL) async -> Result<TyperetUpdateManifest, TyperetUpdateError> {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = manifestFetchTimeoutSeconds
        config.timeoutIntervalForResource = manifestFetchTimeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let redirectGuard = TyperetManifestRedirectDelegate()
        let session = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure(.invalidManifest("HTTP レスポンスを取得できませんでした"))
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                return .failure(.downloadFailed("HTTP \(httpResponse.statusCode)"))
            }
            if let finalURL = httpResponse.url, !TyperetUpdateDownloadPolicy.isAllowedManifestURL(finalURL) {
                return .failure(.disallowedURL(finalURL.absoluteString))
            }
            let manifest = try TyperetUpdateManifest.parse(data: data)
            return .success(manifest)
        } catch let error as TyperetUpdateError {
            return .failure(error)
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
    }

    nonisolated private static func verifyDownloadedPackage(
        at packageURL: URL,
        manifest: TyperetUpdateManifest
    ) -> Result<Void, TyperetUpdateError> {
        // 1. File size validation
        let fileSize: Int64
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: packageURL.path)
            guard let number = attributes[.size] as? NSNumber else {
                return .failure(.downloadFailed("ファイルサイズを取得できませんでした"))
            }
            fileSize = number.int64Value
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
        if fileSize <= 0 || fileSize > TyperetUpdaterCore.maxPackageSizeBytes {
            return .failure(.fileTooLarge(limit: TyperetUpdaterCore.maxPackageSizeBytes, actual: fileSize))
        }
        if let expectedSize = manifest.size, fileSize != expectedSize {
            return .failure(.fileSizeMismatch(expected: expectedSize, actual: fileSize))
        }

        // 2. Streaming SHA-256 checksum validation
        let actualSHA256: String
        do {
            actualSHA256 = try computeSHA256Hex(ofFileAt: packageURL)
        } catch {
            return .failure(.downloadFailed("SHA-256 計算に失敗しました: \(error.localizedDescription)"))
        }
        guard actualSHA256 == manifest.sha256 else {
            return .failure(.checksumMismatch(expected: manifest.sha256, actual: actualSHA256))
        }

        // 3. Developer ID Installer signature & Team ID validation
        let pkgutilResult = runCommand(
            executablePath: "/usr/sbin/pkgutil",
            arguments: ["--check-signature", packageURL.path]
        )
        if case .failure(let error) = TyperetUpdaterCore.verifyPkgutilSignatureOutput(
            pkgutilResult.combinedOutput,
            exitCode: pkgutilResult.exitCode
        ) {
            return .failure(error)
        }

        // 4. Apple Notarization / Gatekeeper assessment
        let spctlResult = runCommand(
            executablePath: "/usr/sbin/spctl",
            arguments: ["--assess", "-vv", "--type", "install", packageURL.path]
        )
        if case .failure(let error) = TyperetUpdaterCore.verifySpctlAssessmentOutput(
            spctlResult.combinedOutput,
            exitCode: spctlResult.exitCode
        ) {
            return .failure(error)
        }

        // 5. Anti-replay verification against signed Distribution XML inside the .pkg
        let expandTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("typeret-pkg-verify-\(UUID().uuidString)", isDirectory: true)
        let expandedDir = expandTempRoot.appendingPathComponent("expanded", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: expandTempRoot) }

        do {
            try FileManager.default.createDirectory(
                at: expandTempRoot,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return .failure(.packageMetadataMismatch("検証用一時ディレクトリを作成できませんでした"))
        }

        let expandResult = runCommand(
            executablePath: "/usr/sbin/pkgutil",
            arguments: ["--expand", packageURL.path, expandedDir.path]
        )
        guard expandResult.exitCode == 0 else {
            return .failure(.packageMetadataMismatch("pkgutil --expand が失敗しました（終了コード \(expandResult.exitCode)）"))
        }
        let distributionURL = expandedDir.appendingPathComponent("Distribution")
        guard let distributionData = try? Data(contentsOf: distributionURL) else {
            return .failure(.packageMetadataMismatch("パッケージ内に Distribution ファイルが見つかりません"))
        }
        return TyperetUpdaterCore.verifyDistributionXML(
            distributionData,
            expectedVersion: manifest.version,
            expectedBuild: manifest.build
        )
    }

    nonisolated private static func computeSHA256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 64 * 1024
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private struct CommandOutput {
        let exitCode: Int32
        let combinedOutput: String
    }

    nonisolated private static func runCommand(executablePath: String, arguments: [String]) -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return CommandOutput(exitCode: -1, combinedOutput: error.localizedDescription)
        }
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        let combined = [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        return CommandOutput(exitCode: process.terminationStatus, combinedOutput: combined)
    }
}

private final class TyperetManifestRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              TyperetUpdateDownloadPolicy.isAllowedManifestURL(nextURL)
        else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class TyperetPackageDownloader: NSObject, URLSessionDownloadDelegate {
    private let manifest: TyperetUpdateManifest
    private let onProgress: (Double?) -> Void
    private let onCompletion: (Result<URL, TyperetUpdateError>) -> Void
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private let lock = NSLock()
    private var isFinished = false
    private var blockedRedirectURL: String?

    init(
        manifest: TyperetUpdateManifest,
        timeout: TimeInterval,
        onProgress: @escaping (Double?) -> Void,
        onCompletion: @escaping (Result<URL, TyperetUpdateError>) -> Void
    ) {
        self.manifest = manifest
        self.onProgress = onProgress
        self.onCompletion = onCompletion
        super.init()

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start() {
        var request = URLRequest(url: manifest.downloadURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session?.downloadTask(with: request)
        downloadTask = task
        task?.resume()
    }

    func cancel() {
        downloadTask?.cancel()
        finish(with: .failure(.downloadFailed("cancelled")))
    }

    private func finish(with result: Result<URL, TyperetUpdateError>) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let currentSession = session
        session = nil
        downloadTask = nil
        lock.unlock()

        currentSession?.invalidateAndCancel()
        onCompletion(result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              TyperetUpdateDownloadPolicy.isAllowedDownloadURL(nextURL)
        else {
            lock.lock()
            blockedRedirectURL = request.url?.absoluteString ?? "(missing)"
            lock.unlock()
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > TyperetUpdaterCore.maxPackageSizeBytes {
            downloadTask.cancel()
            finish(with: .failure(.fileTooLarge(limit: TyperetUpdaterCore.maxPackageSizeBytes, actual: totalBytesWritten)))
            return
        }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (manifest.size ?? 0)
        if expected > 0 {
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected)))
            onProgress(fraction)
        } else {
            onProgress(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse {
            guard (200...299).contains(httpResponse.statusCode) else {
                finish(with: .failure(.downloadFailed("HTTP \(httpResponse.statusCode)")))
                return
            }
            if let finalURL = httpResponse.url,
               !TyperetUpdateDownloadPolicy.isAllowedDownloadURL(finalURL) {
                finish(with: .failure(.disallowedURL(finalURL.absoluteString)))
                return
            }
        }

        do {
            let stagingDir = try Self.preparePrivateStagingDirectory()
            let destinationURL = stagingDir.appendingPathComponent(manifest.safePackageFilename)
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: location, to: destinationURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
            finish(with: .success(destinationURL))
        } catch let error as TyperetUpdateError {
            finish(with: .failure(error))
        } catch {
            finish(with: .failure(.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        let blocked = blockedRedirectURL
        lock.unlock()
        if let blocked {
            finish(with: .failure(.disallowedURL(blocked)))
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(with: .failure(.downloadFailed("cancelled")))
        } else {
            finish(with: .failure(.downloadFailed(error.localizedDescription)))
        }
    }

    private static func preparePrivateStagingDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("typeret-updates", isDirectory: true)
        var st = stat()
        if lstat(dir.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK || (st.st_mode & S_IFMT) != S_IFDIR {
                throw TyperetUpdateError.downloadFailed("一時アップデートディレクトリが安全ではありません")
            }
        } else {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }
}
