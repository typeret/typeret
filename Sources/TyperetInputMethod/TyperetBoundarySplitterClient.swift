import Darwin
import Foundation
import TyperetInputMethodCore

struct TyperetBoundarySplitResult: Equatable, Sendable {
    var splitIdx: Int?
    var pWait: Double
    var pSplit: Double
    var maxCharProb: Double
    var latencyMs: Double
}

/// Manages the local MLX ModernBERT boundary splitter sidecar
/// (`typeret-boundary-splitter`) for zero-network local boundary prediction
/// before sending split chunks to Cloud 31B.
final class TyperetBoundarySplitterClient: @unchecked Sendable {
    static let shared = TyperetBoundarySplitterClient()

    private let queue = DispatchQueue(label: "app.typeret.boundary-splitter", qos: .userInitiated)
    private let idleReclaimSeconds: TimeInterval = 300.0
    private let respawnBackoffSeconds: TimeInterval = 10.0

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var stdoutFD: Int32 = -1
    #if DEBUG || TYPERET_DEV_BUILD
    private var stderrLogHandle: FileHandle?
    #endif
    private var lastFailureAt: Date?
    private var lastActivityAt: Date?
    private var idleReclaimTask: Task<Void, Never>?

    private init() {}

    #if DEBUG || TYPERET_DEV_BUILD
    static func logFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/typeret", isDirectory: true)
            .appendingPathComponent("boundary-splitter.log")
    }
    #endif

    var modelDirectoryURL: URL {
        TyperetBoundarySplitterPaths.resolveModelDirectoryURL()
            ?? TyperetBoundarySplitterPaths.defaultModelDirectoryURL()
    }

    var isAvailable: Bool {
        TyperetBoundarySplitterPaths.resolveEngineExecutable() != nil
            && TyperetBoundarySplitterPaths.hasRequiredModelFiles(in: modelDirectoryURL)
    }

    func warmupIfAvailable() {
        guard isAvailable else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard let response = self.sendRequestLocked(["op": "warmup"], timeoutMs: 15_000) else { return }
            let ms = (response["warmup_ms"] as? NSNumber)?.doubleValue ?? 0.0
            TyperetLogger.shared.info(
                event: "boundary_splitter.warmed",
                component: "auto_chunk",
                data: ["warmup_ms": ms]
            )
            self.scheduleIdleReclaimLocked()
        }
    }

    func predictSplit(before: String, rawInput: String) async -> TyperetBoundarySplitResult? {
        guard isAvailable else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let payload: [String: Any] = [
                    "op": "predict_split",
                    "before": before,
                    "raw_input": rawInput
                ]
                guard let response = self.sendRequestLocked(payload),
                      response["error"] == nil
                else {
                    continuation.resume(returning: nil)
                    return
                }
                self.scheduleIdleReclaimLocked()
                let splitIdx = (response["split_idx"] as? NSNumber)?.intValue
                let pWait = (response["p_wait"] as? NSNumber)?.doubleValue ?? 1.0
                let pSplit = (response["p_split"] as? NSNumber)?.doubleValue ?? 0.0
                let maxCharProb = (response["max_char_prob"] as? NSNumber)?.doubleValue ?? 0.0
                let latencyMs = (response["latency_ms"] as? NSNumber)?.doubleValue ?? 0.0
                continuation.resume(
                    returning: TyperetBoundarySplitResult(
                        splitIdx: splitIdx,
                        pWait: pWait,
                        pSplit: pSplit,
                        maxCharProb: maxCharProb,
                        latencyMs: latencyMs
                    )
                )
            }
        }
    }

    func stop() {
        queue.sync {
            idleReclaimTask?.cancel()
            idleReclaimTask = nil
            terminateProcessLocked()
        }
    }

    private func scheduleIdleReclaimLocked() {
        let now = Date()
        lastActivityAt = now
        idleReclaimTask?.cancel()
        let delayNs = UInt64(idleReclaimSeconds * 1_000_000_000)
        idleReclaimTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            self.queue.async {
                guard let last = self.lastActivityAt,
                      Date().timeIntervalSince(last) >= self.idleReclaimSeconds - 1.0,
                      self.process?.isRunning == true
                else {
                    return
                }
                _ = self.sendRequestLocked(["op": "release_idle_memory"])
            }
        }
    }

    private func ensureRunningLocked() -> Bool {
        if let proc = process, proc.isRunning, stdinHandle != nil, stdoutFD >= 0 {
            return true
        }
        if let lastFailureAt, Date().timeIntervalSince(lastFailureAt) < respawnBackoffSeconds {
            return false
        }
        terminateProcessLocked()
        guard let engineURL = TyperetBoundarySplitterPaths.resolveEngineExecutable(),
              TyperetBoundarySplitterPaths.hasRequiredModelFiles(in: modelDirectoryURL)
        else {
            return false
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let proc = Process()
        proc.executableURL = engineURL
        proc.arguments = [
            "--splitter-dir", modelDirectoryURL.path,
            "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)
        ]
        proc.currentDirectoryURL = modelDirectoryURL
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe

        #if DEBUG || TYPERET_DEV_BUILD
        let logURL = Self.logFileURL()
        try? FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let logHandle = try? FileHandle(forWritingTo: logURL) {
            try? logHandle.truncate(atOffset: 0)
            proc.standardError = logHandle
            stderrLogHandle = logHandle
        }
        #else
        proc.standardError = FileHandle.nullDevice
        #endif

        do {
            try proc.run()
        } catch {
            lastFailureAt = Date()
            TyperetLogger.shared.error(
                event: "boundary_splitter.spawn_failed",
                component: "auto_chunk",
                data: ["error": error.localizedDescription]
            )
            return false
        }

        process = proc
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutFD = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
        stdoutBuffer.removeAll(keepingCapacity: true)
        try? stdoutPipe.fileHandleForReading.close()
        return stdoutFD >= 0
    }

    private func sendRequestLocked(_ payload: [String: Any], timeoutMs: Int32 = 3_000) -> [String: Any]? {
        guard ensureRunningLocked(),
              let stdinHandle,
              stdoutFD >= 0,
              let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [])
        else {
            return nil
        }

        var lineData = jsonData
        lineData.append(0x0A)
        do {
            try stdinHandle.write(contentsOf: lineData)
        } catch {
            lastFailureAt = Date()
            terminateProcessLocked()
            return nil
        }

        guard let line = readLineLocked(timeoutMs: timeoutMs) else {
            lastFailureAt = Date()
            terminateProcessLocked()
            return nil
        }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private func readLineLocked(timeoutMs: Int32) -> Data? {
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, timeoutMs)) * 1_000_000
        while true {
            if let nlIndex = stdoutBuffer.firstIndex(of: 0x0A) {
                let line = stdoutBuffer.prefix(upTo: nlIndex)
                stdoutBuffer.removeSubrange(...nlIndex)
                return Data(line)
            }
            let nowNs = DispatchTime.now().uptimeNanoseconds
            guard nowNs < deadlineNs else {
                return nil
            }
            let remainingMs = Int32(min(Int64(Int32.max), max(1, Int64((deadlineNs - nowNs) / 1_000_000))))
            var pfd = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                return nil
            }
            if ready == 0 {
                return nil
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(stdoutFD, &chunk, chunk.count)
            if n > 0 {
                stdoutBuffer.append(contentsOf: chunk[0..<n])
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    private func terminateProcessLocked() {
        try? stdinHandle?.close()
        stdinHandle = nil
        if stdoutFD >= 0 {
            Darwin.close(stdoutFD)
            stdoutFD = -1
        }
        stdoutBuffer.removeAll(keepingCapacity: false)
        if let proc = process {
            if proc.isRunning {
                proc.terminate()
            }
            process = nil
        }
        #if DEBUG || TYPERET_DEV_BUILD
        try? stderrLogHandle?.close()
        stderrLogHandle = nil
        #endif
    }
}
