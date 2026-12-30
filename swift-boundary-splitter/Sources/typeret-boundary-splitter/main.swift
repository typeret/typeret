import Darwin
import Foundation
import MLX
import MLXNN

struct ModernBertBoundarySplitterMeta: Decodable {
    var clsTokenId: Int
    var sepTokenId: Int
    var unkTokenId: Int
    var maxBeforeTokens: Int
    var maxRawChars: Int
    var minCommitLen: Int
    var tailMargin: Int
    var triggerLen: Int
    var retryStep: Int
    var splitThreshold: Double
    var waitThreshold: Double
    var charToId: [String: Int]
    var encoderConfig: ModernBertEncoderConfig
    var quantization: ModernBertQuantization?

    enum CodingKeys: String, CodingKey {
        case clsTokenId = "cls_token_id"
        case sepTokenId = "sep_token_id"
        case unkTokenId = "unk_token_id"
        case maxBeforeTokens = "max_before_tokens"
        case maxRawChars = "max_raw_chars"
        case minCommitLen = "min_commit_len"
        case tailMargin = "tail_margin"
        case triggerLen = "trigger_len"
        case retryStep = "retry_step"
        case splitThreshold = "split_threshold"
        case waitThreshold = "wait_threshold"
        case charToId = "char_to_id"
        case encoderConfig = "encoder_config"
        case quantization
    }
}

/// Pure-Swift SentencePiece Unigram Viterbi tokenizer matching HuggingFace `tokenizers`
/// for `sbintuitions/modernbert-ja-310m` (Metaspace replacement `▁`, prepend_scheme `never`,
/// byte_fallback `true`, no normalizer).
final class ModernBertUnigramTokenizer {
    private final class TrieNode {
        var children: [UInt8: TrieNode] = [:]
        var tokenId: Int = -1
        var score: Double = 0.0
    }

    private let root = TrieNode()
    private let unkId: Int
    private let unkScore: Double
    private let byteFallback: Bool
    private var byteTokenIds: [Int] // length 256, -1 if unavailable
    private var addedTokens: [(text: String, id: Int)] = []

    init(tokenizerJSONURL: URL) throws {
        let data = try Data(contentsOf: tokenizerJSONURL)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = obj["model"] as? [String: Any],
              let vocab = model["vocab"] as? [[Any]]
        else {
            throw NSError(domain: "typeret-splitter", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Invalid tokenizer.json structure at \(tokenizerJSONURL.path)",
            ])
        }

        self.unkId = (model["unk_id"] as? NSNumber)?.intValue ?? 0
        self.byteFallback = (model["byte_fallback"] as? Bool) ?? true
        self.byteTokenIds = Array(repeating: -1, count: 256)

        var addedSet = Set<String>()
        if let added = obj["added_tokens"] as? [[String: Any]] {
            for item in added {
                if let id = (item["id"] as? NSNumber)?.intValue,
                   let content = item["content"] as? String,
                   !content.isEmpty {
                    addedTokens.append((text: content, id: id))
                    addedSet.insert(content)
                }
            }
            // Match longer added tokens first
            addedTokens.sort { $0.text.utf8.count > $1.text.utf8.count }
        }

        var minScore = 0.0
        for (idx, entry) in vocab.enumerated() {
            guard entry.count >= 2,
                  let piece = entry[0] as? String,
                  let scoreNum = entry[1] as? NSNumber
            else { continue }
            let score = scoreNum.doubleValue
            if score < minScore {
                minScore = score
            }
            // Detect <0xXX> byte fallback pieces
            if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">") {
                let hex = piece.dropFirst(3).dropLast(1)
                if let byteVal = UInt8(hex, radix: 16) {
                    byteTokenIds[Int(byteVal)] = idx
                }
                continue
            }
            // Skip zero-score special / added tokens from Unigram trie
            if score == 0.0 || addedSet.contains(piece) {
                continue
            }
            Self.insertPiece(piece, id: idx, score: score, into: root)
        }
        self.unkScore = minScore - 10.0
    }

    private static func insertPiece(_ piece: String, id: Int, score: Double, into root: TrieNode) {
        var node = root
        for b in piece.utf8 {
            if let next = node.children[b] {
                node = next
            } else {
                let created = TrieNode()
                node.children[b] = created
                node = created
            }
        }
        node.tokenId = id
        node.score = score
    }

    func encode(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        // Fast path when no '<' is present (all added_tokens in modernbert-ja-310m start with '<').
        if !text.contains("<") {
            return encodeSegment(text)
        }
        var result: [Int] = []
        var cursor = text.startIndex
        var segmentStart = cursor
        while cursor < text.endIndex {
            var matched: (text: String, id: Int)?
            if text[cursor] == "<" {
                for tok in addedTokens {
                    if text[cursor...].hasPrefix(tok.text) {
                        matched = tok
                        break
                    }
                }
            }
            if let matched {
                if segmentStart < cursor {
                    result.append(contentsOf: encodeSegment(String(text[segmentStart..<cursor])))
                }
                result.append(matched.id)
                cursor = text.index(cursor, offsetBy: matched.text.count)
                segmentStart = cursor
            } else {
                cursor = text.index(after: cursor)
            }
        }
        if segmentStart < text.endIndex {
            result.append(contentsOf: encodeSegment(String(text[segmentStart..<text.endIndex])))
        }
        return result
    }

    private func encodeSegment(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        // Metaspace pre-tokenizer: replacement='▁', prepend_scheme='never', split=False
        let normalized = text.replacingOccurrences(of: " ", with: "\u{2581}")
        let bytes = Array(normalized.utf8)
        let n = bytes.count
        guard n > 0 else { return [] }

        var bestScore = Array(repeating: -Double.infinity, count: n + 1)
        var backStart = Array(repeating: -1, count: n + 1)
        var backTokenId = Array(repeating: -1, count: n + 1)
        bestScore[0] = 0.0

        var i = 0
        while i < n {
            // Compute UTF-8 scalar length at byte offset i
            let lead = bytes[i]
            let charLen: Int
            if lead < 0x80 {
                charLen = 1
            } else if (lead & 0xE0) == 0xC0 {
                charLen = min(2, n - i)
            } else if (lead & 0xF0) == 0xE0 {
                charLen = min(3, n - i)
            } else {
                charLen = min(4, n - i)
            }

            let baseScore = bestScore[i]
            if baseScore.isFinite {
                var matchedSingleChar = false
                var node = root
                var j = i
                while j < n {
                    guard let next = node.children[bytes[j]] else { break }
                    node = next
                    j += 1
                    if node.tokenId >= 0 {
                        let candScore = baseScore + node.score
                        if candScore > bestScore[j] {
                            bestScore[j] = candScore
                            backStart[j] = i
                            backTokenId[j] = node.tokenId
                        }
                        if j == i + charLen {
                            matchedSingleChar = true
                        }
                    }
                }
                if !matchedSingleChar {
                    let end = i + charLen
                    let candScore = baseScore + unkScore
                    if candScore > bestScore[end] {
                        bestScore[end] = candScore
                        backStart[end] = i
                        backTokenId[end] = -1 // fallback marker
                    }
                }
            }
            i += charLen
        }

        // Backtrack
        var spans: [(start: Int, end: Int, tokenId: Int)] = []
        var pos = n
        while pos > 0 {
            let prev = backStart[pos]
            guard prev >= 0 else { break }
            spans.append((start: prev, end: pos, tokenId: backTokenId[pos]))
            pos = prev
        }
        spans.reverse()

        var out: [Int] = []
        out.reserveCapacity(spans.count)
        var prevWasUnk = false
        for span in spans {
            if span.tokenId >= 0 {
                out.append(span.tokenId)
                prevWasUnk = false
            } else if byteFallback {
                for bIdx in span.start..<span.end {
                    let b = Int(bytes[bIdx])
                    let tid = byteTokenIds[b]
                    out.append(tid >= 0 ? tid : unkId)
                }
                prevWasUnk = false
            } else {
                if !prevWasUnk {
                    out.append(unkId)
                    prevWasUnk = true
                }
            }
        }
        return out
    }
}

final class ModernBertBoundarySplitterNet: Module {
    @ModuleInfo var encoder: ModernBertEncoder
    @ModuleInfo(key: "head_norm") var headNorm: LayerNorm
    @ModuleInfo(key: "head_proj") var headProj: Linear

    init(config: ModernBertEncoderConfig) {
        let h = config.hiddenSize
        self._encoder.wrappedValue = ModernBertEncoder(config: config)
        self._headNorm.wrappedValue = LayerNorm(dimensions: h, eps: 1e-5, affine: true, bias: true)
        self._headProj.wrappedValue = Linear(h, 1, bias: true)
        super.init()
    }

    func callAsFunction(inputIds: MLXArray, attentionMask: MLXArray) -> MLXArray {
        let h = encoder(inputIds, attentionMask: attentionMask).asType(.float32)
        return headProj(headNorm(h)).squeezed(axis: -1)
    }
}

struct BoundarySplitPrediction {
    var splitIdx: Int?
    var pWait: Double
    var pSplit: Double
    var maxCharProb: Double
    var seqLen: Int
    var latencyMs: Double
}

final class ModernBertBoundarySplitterService {
    let splitterDir: URL
    let meta: ModernBertBoundarySplitterMeta
    let tokenizer: ModernBertUnigramTokenizer
    private let charToId: [Character: Int]
    private var net: ModernBertBoundarySplitterNet?

    init(splitterDir: URL) throws {
        self.splitterDir = splitterDir
        let metaURL = splitterDir.appendingPathComponent("mlx_splitter_meta.json")
        let metaData = try Data(contentsOf: metaURL)
        let decoded = try JSONDecoder().decode(ModernBertBoundarySplitterMeta.self, from: metaData)
        self.meta = decoded
        var mapping: [Character: Int] = [:]
        mapping.reserveCapacity(decoded.charToId.count)
        for (k, v) in decoded.charToId {
            if let ch = k.first, k.count == 1 {
                mapping[ch] = v
            }
        }
        self.charToId = mapping
        self.tokenizer = try ModernBertUnigramTokenizer(
            tokenizerJSONURL: splitterDir.appendingPathComponent("tokenizer.json")
        )
    }

    private func ensureNet() throws -> ModernBertBoundarySplitterNet {
        if let net { return net }
        let weightsURL = splitterDir.appendingPathComponent("mlx_splitter.safetensors")
        let weights = try loadArrays(url: weightsURL)
        let model = ModernBertBoundarySplitterNet(config: meta.encoderConfig)
        if let q = meta.quantization {
            let mode: QuantizationMode = q.mode == "mxfp4" ? .mxfp4 : .affine
            quantize(model: model) { _, module in
                let weight: MLXArray? = (module as? Embedding)?.weight
                    ?? (module as? Linear)?.weight
                guard let w = weight, w.ndim == 2,
                      w.shape[0] >= 64, w.shape[1] % q.groupSize == 0
                else { return nil }
                return (q.groupSize, q.bits, mode)
            }
        }
        try model.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
        eval(model.parameters())
        self.net = model
        return model
    }

    func encodeBefore(_ before: String) -> [Int] {
        guard !before.isEmpty else { return [] }
        let clipped = before.count > 80 ? String(before.suffix(80)) : before
        let ids = tokenizer.encode(clipped)
        if ids.count > meta.maxBeforeTokens {
            return Array(ids.suffix(meta.maxBeforeTokens))
        }
        return ids
    }

    func encodeHybrid(before: String, rawInput: String) -> (inputIds: [Int32], rawStart: Int, rawLen: Int) {
        let beforeIds = encodeBefore(before)
        let rawChars = Array(rawInput.prefix(meta.maxRawChars))
        var ids: [Int32] = []
        ids.reserveCapacity(1 + beforeIds.count + 1 + rawChars.count + 1)
        ids.append(Int32(meta.clsTokenId))
        for tid in beforeIds {
            ids.append(Int32(tid))
        }
        ids.append(Int32(meta.sepTokenId))
        let rawStart = ids.count
        for ch in rawChars {
            ids.append(Int32(charToId[ch] ?? meta.unkTokenId))
        }
        ids.append(Int32(meta.sepTokenId))
        return (ids, rawStart, rawChars.count)
    }

    func warmup() throws -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let model = try ensureNet()
        let dummy = MLXArray([Int32](repeating: Int32(meta.clsTokenId), count: 80)).reshaped(1, 80)
        let mask = MLXArray([Int32](repeating: 1, count: 80)).reshaped(1, 80)
        let out = model(inputIds: dummy, attentionMask: mask)
        eval(out)
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
    }

    func releaseIdleMemory() -> Bool {
        let wasLoaded = net != nil
        net = nil
        Memory.clearCache()
        return wasLoaded
    }

    func predictSplit(
        before: String,
        rawInput: String,
        splitThresholdOverride: Double? = nil,
        waitThresholdOverride: Double? = nil
    ) throws -> BoundarySplitPrediction {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let encoded = encodeHybrid(before: before, rawInput: rawInput)
        let hi = encoded.rawLen - meta.tailMargin
        guard hi >= meta.minCommitLen else {
            return BoundarySplitPrediction(
                splitIdx: nil,
                pWait: 1.0,
                pSplit: 0.0,
                maxCharProb: 0.0,
                seqLen: encoded.inputIds.count,
                latencyMs: Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            )
        }

        let model = try ensureNet()
        let seqLen = encoded.inputIds.count
        let idsArr = MLXArray(encoded.inputIds).reshaped(1, seqLen)
        let maskArr = MLXArray([Int32](repeating: 1, count: seqLen)).reshaped(1, seqLen)
        let logits = model(inputIds: idsArr, attentionMask: maskArr)[0]
        let probsArr = sigmoid(logits)
        eval(probsArr)
        let probs = probsArr.asType(.float32).asArray(Float.self)

        let pWait = Double(probs[0])
        let splitTh = splitThresholdOverride ?? meta.splitThreshold
        let waitTh = waitThresholdOverride ?? meta.waitThreshold

        var maxCharProb = 0.0
        var chosenIdx: Int? = nil
        var chosenProb = 0.0
        for idx in stride(from: hi, through: meta.minCommitLen, by: -1) {
            let p = Double(probs[encoded.rawStart + idx - 1])
            if p > maxCharProb {
                maxCharProb = p
            }
            if chosenIdx == nil && p >= splitTh {
                chosenIdx = idx
                chosenProb = p
            }
        }
        if pWait >= waitTh {
            chosenIdx = nil
            chosenProb = 0.0
        }

        let latencyMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        return BoundarySplitPrediction(
            splitIdx: chosenIdx,
            pWait: pWait,
            pSplit: chosenProb,
            maxCharProb: maxCharProb,
            seqLen: seqLen,
            latencyMs: (latencyMs * 100.0).rounded() / 100.0
        )
    }
}

private func send(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
       let line = String(data: data, encoding: .utf8) {
        print(line)
        fflush(stdout)
    }
}

private func startParentWatchdogIfNeeded(parentPID: Int32) {
    guard parentPID > 1 else { return }
    DispatchQueue.global(qos: .utility).async {
        while true {
            sleep(1)
            if getppid() == 1 || (kill(parentPID, 0) != 0 && errno == ESRCH) {
                exit(0)
            }
        }
    }
}

private let args = CommandLine.arguments
private func argURL(_ flag: String) -> URL? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return URL(fileURLWithPath: args[idx + 1])
}
private func argInt32(_ flag: String) -> Int32 {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return 0 }
    return Int32(args[idx + 1]) ?? 0
}

guard let splitterDir = argURL("--splitter-dir") else {
    FileHandle.standardError.write("usage: typeret-boundary-splitter --splitter-dir PATH [--parent-pid PID]\n".data(using: .utf8)!)
    exit(2)
}

Memory.cacheLimit = 64 * 1024 * 1024
startParentWatchdogIfNeeded(parentPID: argInt32("--parent-pid"))
do {
    let service = try ModernBertBoundarySplitterService(splitterDir: splitterDir)
    FileHandle.standardError.write(
        "[typeret-splitter] ready dir=\(splitterDir.path) trigger=\(service.meta.triggerLen)/+\(service.meta.retryStep) th=(\(service.meta.splitThreshold),\(service.meta.waitThreshold))\n"
            .data(using: .utf8)!
    )
    while let line = readLine(strippingNewline: true) {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
        do {
            guard let req = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                send(["error": "request must be a JSON object"])
                continue
            }
            let op = req["op"] as? String ?? ""
            switch op {
            case "warmup":
                let ms = try service.warmup()
                send(["status": "warm", "warmup_ms": (ms * 100.0).rounded() / 100.0])
            case "release_idle_memory":
                let unloaded = service.releaseIdleMemory()
                send(["status": "reclaimed", "unloaded": unloaded])
            case "predict_split":
                let before = req["before"] as? String ?? ""
                let rawInput = req["raw_input"] as? String ?? ""
                let splitTh = (req["split_threshold"] as? NSNumber)?.doubleValue
                let waitTh = (req["wait_threshold"] as? NSNumber)?.doubleValue
                let res = try service.predictSplit(
                    before: before,
                    rawInput: rawInput,
                    splitThresholdOverride: splitTh,
                    waitThresholdOverride: waitTh
                )
                var out: [String: Any] = [
                    "p_wait": res.pWait,
                    "p_split": res.pSplit,
                    "max_char_prob": res.maxCharProb,
                    "seq_len": res.seqLen,
                    "latency_ms": res.latencyMs,
                ]
                if let idx = res.splitIdx {
                    out["split_idx"] = idx
                } else {
                    out["split_idx"] = NSNull()
                }
                send(out)
            default:
                send(["error": "unsupported splitter op: \(op)"])
            }
        } catch {
            send(["error": "\(error)"])
        }
    }
    exit(0)
} catch {
    FileHandle.standardError.write("failed to initialize splitter: \(error)\n".data(using: .utf8)!)
    exit(1)
}
