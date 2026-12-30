import Foundation
import TyperetInputMethodCore

private let rawInput = CommandLine.arguments.dropFirst().first ?? "kyouhakaigigaaru"
private let fakeSlow = ProcessInfo.processInfo.environment["TYPERET_FAKE_SLOW_RESULT"]
private let candidateKeysRaw = ProcessInfo.processInfo.environment["TYPERET_HARNESS_CANDIDATE_KEYS"] ?? ""
private let candidateTokens = candidateKeysRaw
    .split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty }
private let session = TyperetInputSession()
private var markedTextHistory: [String] = []
private var selectedCandidateHistory: [String] = []
private var candidateCommittedTexts: [String] = []
private var lastCandidateList: [String] = []

func markedText() -> String {
    session.displayText()
}

func recordCandidateState() {
    markedTextHistory.append(markedText())
    selectedCandidateHistory.append(session.selectedCandidateText ?? session.directConversionText ?? "")
    if session.isSelectingCandidate {
        lastCandidateList = session.candidateList
    }
}

for character in rawInput.map(String.init) {
    session.insert(character)
    markedTextHistory.append(markedText())
}

var decision: TyperetEnterDecision?

if !candidateTokens.isEmpty {
    for token in candidateTokens {
        switch token {
        case "tab":
            _ = session.handleTab {
                TyperetCandidateGenerator.generate(
                    rawBuffer: session.snapshot.rawBuffer,
                    userDictionaryEntries: [],
                    staticDictionary: TyperetStaticDictionaryStore.shared.current()
                )
            }
            if session.isSelectingCandidate {
                lastCandidateList = session.candidateList
            }
        case "f6":
            _ = session.applyDirectConversion(.hiragana)
        case "f7":
            _ = session.applyDirectConversion(.fullwidthKatakana)
        case "f8":
            _ = session.applyDirectConversion(.halfwidthKatakana)
        case "f9":
            _ = session.applyDirectConversion(.fullwidthAlphanumeric)
        case "shift-tab", "up":
            _ = session.retreatCandidateSelection()
        case "down":
            _ = session.advanceCandidateSelection()
        case "enter":
            if session.isSelectingCandidate {
                if let selected = session.commitSelectedCandidateAndClear() {
                    decision = selected
                    candidateCommittedTexts.append(selected.commitText)
                }
            } else if session.isDirectConverting {
                if let converted = session.commitDirectConversionAndClear() {
                    decision = converted
                    candidateCommittedTexts.append(converted.commitText)
                }
            } else if let rawDecision = session.enterDecision() {
                decision = rawDecision
                _ = session.clear()
            }
        case "esc":
            if session.isSelectingCandidate {
                _ = session.cancelCandidateSelection()
            } else if session.isDirectConverting {
                _ = session.cancelDirectConversion()
            } else {
                _ = session.clear()
            }
        case "backspace":
            _ = session.backspace()
            if session.snapshot.rawBuffer.isEmpty {
                _ = session.clear()
            }
        default:
            if token.hasPrefix("char:") {
                let text = String(token.dropFirst("char:".count))
                if session.isSelectingCandidate,
                   let selected = session.commitSelectedCandidateAndClear() {
                    decision = selected
                    candidateCommittedTexts.append(selected.commitText)
                } else if session.isDirectConverting,
                          let converted = session.commitDirectConversionAndClear() {
                    decision = converted
                    candidateCommittedTexts.append(converted.commitText)
                }
                session.insert(text)
            }
        }
        recordCandidateState()
    }
}

if decision == nil, let fakeSlow {
    if let request = session.enqueueFinalEnterRequest().request {
        decision = session.completeConversionRequest(
            id: request.id,
            rawPrefix: request.rawPrefix,
            commitText: fakeSlow
        )?.decision
        markedTextHistory.append(markedText())
    }
}
if decision == nil {
    if session.isSelectingCandidate {
        decision = session.commitSelectedCandidateAndClear()
    } else if session.isDirectConverting {
        decision = session.commitDirectConversionAndClear()
    } else if let rawDecision = session.enterDecision() {
        decision = rawDecision
        _ = session.clear()
    }
}

let output: [String: Any] = [
    "raw_input": rawInput,
    "marked_text_history": markedTextHistory,
    "selected_candidate_history": selectedCandidateHistory,
    "candidate_keys": candidateKeysRaw,
    "candidate_list": lastCandidateList,
    "committed_candidates": candidateCommittedTexts,
    "is_selecting_candidate": session.isSelectingCandidate,
    "slow_source": fakeSlow == nil ? "none" : "fake",
    "commit_text": decision?.commitText as Any
]
let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
if let outputPath = ProcessInfo.processInfo.environment["TYPERET_HARNESS_OUTPUT_PATH"] {
    try data.write(to: URL(fileURLWithPath: outputPath))
}
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data("\n".utf8))
