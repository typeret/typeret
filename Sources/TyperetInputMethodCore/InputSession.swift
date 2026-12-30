import Foundation

public struct TyperetInputSnapshot: Equatable, Sendable {
    public var rawBuffer: String
    public var cursorPosition: Int
    public var activeSlowRequestID: Int
    public var activeSlowRawInput: String?

    public init(
        rawBuffer: String = "",
        cursorPosition: Int = 0,
        activeSlowRequestID: Int = 0,
        activeSlowRawInput: String? = nil
    ) {
        self.rawBuffer = rawBuffer
        self.cursorPosition = min(max(0, cursorPosition), rawBuffer.count)
        self.activeSlowRequestID = activeSlowRequestID
        self.activeSlowRawInput = activeSlowRawInput
    }
}

public struct TyperetEnterDecision: Equatable, Sendable {
    public var commitText: String

    public init(commitText: String) {
        self.commitText = commitText
    }
}

public enum TyperetConversionChunkKind: Equatable, Sendable {
    case autoChunk
    case finalEnter
    case directWhitespace
}

public struct TyperetConversionRequest: Equatable, Sendable {
    public var id: Int
    public var rawPrefix: String
    public var rawInput: String
    public var leadingWhitespace: String
    public var trailingWhitespace: String
    public var kind: TyperetConversionChunkKind

    public init(
        id: Int,
        rawPrefix: String,
        rawInput: String? = nil,
        leadingWhitespace: String = "",
        trailingWhitespace: String = "",
        kind: TyperetConversionChunkKind
    ) {
        self.id = id
        self.rawPrefix = rawPrefix
        self.rawInput = rawInput ?? rawPrefix
        self.leadingWhitespace = leadingWhitespace
        self.trailingWhitespace = trailingWhitespace
        self.kind = kind
    }
}

public enum TyperetCandidateTabOutcome: Equatable, Sendable {
    case notHandled
    case started
    case advanced(selectedIndex: Int)
}

public enum TyperetDirectConversionMode: String, Equatable, Sendable {
    case hiragana
    case fullwidthKatakana
    case halfwidthKatakana
    case fullwidthAlphanumeric
}

public struct TyperetDirectCommandForwardingState: Equatable, Sendable {
    public let clientIdentifier: String
    public private(set) var previousCursorLocation: Int
    public private(set) var expectedCursorLocation: Int

    public init?(
        clientIdentifier: String,
        cursorLocation: Int,
        forwardedUTF16Length: Int
    ) {
        guard !clientIdentifier.isEmpty,
              cursorLocation >= 0,
              forwardedUTF16Length > 0
        else {
            return nil
        }
        self.clientIdentifier = clientIdentifier
        self.previousCursorLocation = cursorLocation
        self.expectedCursorLocation = cursorLocation + forwardedUTF16Length
    }

    public func accepts(clientIdentifier: String, cursorLocation: Int) -> Bool {
        guard self.clientIdentifier == clientIdentifier else {
            return false
        }
        return cursorLocation == previousCursorLocation
            || cursorLocation == expectedCursorLocation
    }

    public mutating func recordForwardedUTF16Length(_ length: Int) {
        guard length > 0 else {
            return
        }
        previousCursorLocation = expectedCursorLocation
        expectedCursorLocation += length
    }
}

public final class TyperetInputSession {
    private struct CandidateSelectionState {
        var candidates: [String]
        var selectedIndex: Int
    }

    private struct DirectConversionState: Equatable {
        var mode: TyperetDirectConversionMode
        var variants: [String]
        var selectedIndex: Int

        var text: String {
            variants[selectedIndex]
        }
    }

    private var snapshotValue = TyperetInputSnapshot()
    private var nextSlowRequestID = 1
    private var activeRequest: TyperetConversionRequest?
    private var queuedRequests: [TyperetConversionRequest] = []
    private var candidateSelection: CandidateSelectionState?
    private var directConversion: DirectConversionState?

    public init() {}

    public var snapshot: TyperetInputSnapshot {
        snapshotValue
    }

    public var activeConversionRequest: TyperetConversionRequest? {
        activeRequest
    }

    public var queuedConversionRequests: [TyperetConversionRequest] {
        queuedRequests
    }

    public var hasPendingConversion: Bool {
        activeRequest != nil || !queuedRequests.isEmpty
    }

    public var lockedRawPrefixLength: Int {
        let activeCount = activeRequest?.rawPrefix.count ?? 0
        let queuedCount = queuedRequests.reduce(0) { $0 + $1.rawPrefix.count }
        return min(snapshotValue.rawBuffer.count, activeCount + queuedCount)
    }

    public var unlockedRawSuffix: String {
        let locked = lockedRawPrefixLength
        guard locked < snapshotValue.rawBuffer.count else {
            return ""
        }
        return String(snapshotValue.rawBuffer.dropFirst(locked))
    }

    public var isSelectingCandidate: Bool {
        candidateSelection != nil
    }

    public var isDirectConverting: Bool {
        directConversion != nil
    }

    public var directConversionMode: TyperetDirectConversionMode? {
        directConversion?.mode
    }

    public var directConversionText: String? {
        directConversion?.text
    }

    public var hasLocalConversionPreview: Bool {
        candidateSelection != nil || directConversion != nil
    }

    public var candidateList: [String] {
        candidateSelection?.candidates ?? []
    }

    public var selectedCandidateIndex: Int? {
        candidateSelection?.selectedIndex
    }

    public var selectedCandidateText: String? {
        guard let candidateSelection,
              candidateSelection.candidates.indices.contains(candidateSelection.selectedIndex)
        else {
            return nil
        }
        return candidateSelection.candidates[candidateSelection.selectedIndex]
    }

    /// Applies an immediate local conversion (F6 hiragana, F7 full-width
    /// katakana, F8 half-width katakana, F9 full-width alphanumeric) to the
    /// non-empty raw buffer without opening the candidate panel.  Repeating F9
    /// cycles full-width case variants when multiple distinct forms exist.
    @discardableResult
    public func applyDirectConversion(_ mode: TyperetDirectConversionMode) -> String? {
        guard !snapshotValue.rawBuffer.isEmpty else {
            return nil
        }
        if var current = directConversion, current.mode == mode {
            if current.variants.count > 1 {
                current.selectedIndex = (current.selectedIndex + 1) % current.variants.count
                directConversion = current
            }
            return current.text
        }
        let rawVariants: [String]
        switch mode {
        case .hiragana:
            rawVariants = [TyperetRomajiKana.romajiToHiragana(snapshotValue.rawBuffer)]
        case .fullwidthKatakana:
            rawVariants = [TyperetRomajiKana.romajiToKatakana(snapshotValue.rawBuffer)]
        case .halfwidthKatakana:
            rawVariants = [TyperetRomajiKana.romajiToHalfwidthKatakana(snapshotValue.rawBuffer)]
        case .fullwidthAlphanumeric:
            rawVariants = TyperetRomajiKana.fullwidthASCIIVariants(snapshotValue.rawBuffer)
        }
        let variants = rawVariants.filter { !$0.isEmpty }
        guard let first = variants.first else {
            return nil
        }
        candidateSelection = nil
        invalidatePendingSlowRequests()
        directConversion = DirectConversionState(
            mode: mode,
            variants: variants,
            selectedIndex: 0
        )
        return first
    }

    /// Cancels direct conversion preview and returns to raw marked-text editing.
    @discardableResult
    public func cancelDirectConversion() -> Bool {
        guard directConversion != nil else {
            return false
        }
        directConversion = nil
        return true
    }

    /// Commits the current direct-conversion preview immediately and clears
    /// the composition.
    @discardableResult
    public func commitDirectConversionAndClear() -> TyperetEnterDecision? {
        guard let text = directConversionText, !text.isEmpty else {
            return nil
        }
        _ = clear()
        return TyperetEnterDecision(commitText: text)
    }

    /// Enters local candidate selection for a non-empty raw buffer.  Candidate
    /// strings are deduplicated and empties are dropped.  Returns false when the
    /// raw buffer is empty, selection is already active, or no candidate exists.
    @discardableResult
    public func beginCandidateSelection(candidates: [String]) -> Bool {
        guard !snapshotValue.rawBuffer.isEmpty, candidateSelection == nil else {
            return false
        }
        var unique: [String] = []
        var seen = Set<String>()
        for candidate in candidates where !candidate.isEmpty {
            if seen.insert(candidate).inserted {
                unique.append(candidate)
            }
        }
        guard !unique.isEmpty else {
            return false
        }
        directConversion = nil
        invalidatePendingSlowRequests()
        candidateSelection = CandidateSelectionState(candidates: unique, selectedIndex: 0)
        return true
    }

    /// Tab either starts local candidate selection for a non-empty raw buffer
    /// or advances the active selection.  An empty buffer is never intercepted
    /// and does not invoke the candidate provider.
    public func handleTab(_ candidatesProvider: () -> [String]) -> TyperetCandidateTabOutcome {
        guard !snapshotValue.rawBuffer.isEmpty else {
            return .notHandled
        }
        if isSelectingCandidate {
            _ = advanceCandidateSelection()
            return .advanced(selectedIndex: selectedCandidateIndex ?? 0)
        }
        guard beginCandidateSelection(candidates: candidatesProvider()) else {
            return .notHandled
        }
        return .started
    }

    /// Moves to the next candidate, wrapping from the last to the first.
    @discardableResult
    public func advanceCandidateSelection() -> Bool {
        guard var state = candidateSelection, !state.candidates.isEmpty else {
            return false
        }
        state.selectedIndex = (state.selectedIndex + 1) % state.candidates.count
        candidateSelection = state
        return true
    }

    /// Moves to the previous candidate, wrapping from the first to the last.
    @discardableResult
    public func retreatCandidateSelection() -> Bool {
        guard var state = candidateSelection, !state.candidates.isEmpty else {
            return false
        }
        state.selectedIndex = (state.selectedIndex - 1 + state.candidates.count) % state.candidates.count
        candidateSelection = state
        return true
    }

    @discardableResult
    private func selectCandidate(at index: Int) -> Bool {
        guard var state = candidateSelection, state.candidates.indices.contains(index) else {
            return false
        }
        state.selectedIndex = index
        candidateSelection = state
        return true
    }

    @discardableResult
    public func selectCandidate(matching text: String) -> Bool {
        guard let state = candidateSelection,
              let index = state.candidates.firstIndex(of: text)
        else {
            return false
        }
        return selectCandidate(at: index)
    }

    /// Closes candidate selection and returns to raw marked-text editing.
    @discardableResult
    public func cancelCandidateSelection() -> Bool {
        guard candidateSelection != nil else {
            return false
        }
        candidateSelection = nil
        return true
    }

    /// Commits the currently highlighted candidate immediately and clears the
    /// composition (used by Enter and normal character input while selecting).
    @discardableResult
    public func commitSelectedCandidateAndClear() -> TyperetEnterDecision? {
        guard let selected = selectedCandidateText, !selected.isEmpty else {
            return nil
        }
        _ = clear()
        return TyperetEnterDecision(commitText: selected)
    }

    @discardableResult
    public func insert(_ text: String) -> TyperetInputSnapshot {
        guard !text.isEmpty else {
            return snapshotValue
        }
        candidateSelection = nil
        directConversion = nil
        let editOffset = snapshotValue.cursorPosition
        let index = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: editOffset
        )
        snapshotValue.rawBuffer.insert(contentsOf: text, at: index)
        snapshotValue.cursorPosition += text.count
        invalidateActiveSlowRequest(editedAt: editOffset)
        return snapshotValue
    }

    @discardableResult
    public func backspace() -> TyperetInputSnapshot {
        // Backspace while selecting or direct-converting closes the local
        // preview and deletes one raw character, returning to raw editing.
        candidateSelection = nil
        directConversion = nil
        guard !snapshotValue.rawBuffer.isEmpty,
              snapshotValue.cursorPosition > 0
        else {
            return snapshotValue
        }
        let end = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: snapshotValue.cursorPosition
        )
        let start = snapshotValue.rawBuffer.index(before: end)
        snapshotValue.rawBuffer.removeSubrange(start..<end)
        snapshotValue.cursorPosition -= 1
        invalidateActiveSlowRequest(editedAt: snapshotValue.cursorPosition)
        return snapshotValue
    }

    @discardableResult
    public func deleteForward() -> TyperetInputSnapshot {
        // Forward delete while selecting or direct-converting closes the local
        // preview and deletes one raw character after the cursor, returning to
        // raw editing.
        candidateSelection = nil
        directConversion = nil
        guard !snapshotValue.rawBuffer.isEmpty,
              snapshotValue.cursorPosition < snapshotValue.rawBuffer.count
        else {
            return snapshotValue
        }
        let start = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: snapshotValue.cursorPosition
        )
        let end = snapshotValue.rawBuffer.index(after: start)
        snapshotValue.rawBuffer.removeSubrange(start..<end)
        invalidateActiveSlowRequest(editedAt: snapshotValue.cursorPosition)
        return snapshotValue
    }

    @discardableResult
    public func deleteToEndOfLine() -> TyperetInputSnapshot {
        // Killing to end of line while selecting or direct-converting closes
        // the local preview and deletes from the cursor to the end of the raw
        // buffer, returning to raw editing.
        candidateSelection = nil
        directConversion = nil
        guard !snapshotValue.rawBuffer.isEmpty,
              snapshotValue.cursorPosition < snapshotValue.rawBuffer.count
        else {
            return snapshotValue
        }
        let start = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: snapshotValue.cursorPosition
        )
        snapshotValue.rawBuffer.removeSubrange(start..<snapshotValue.rawBuffer.endIndex)
        invalidateActiveSlowRequest(editedAt: snapshotValue.cursorPosition)
        return snapshotValue
    }

    @discardableResult
    public func deleteToBeginningOfLine() -> TyperetInputSnapshot {
        // Deleting to beginning of line while selecting or direct-converting
        // closes the local preview and deletes from the start of the raw buffer
        // to the cursor, returning to raw editing.
        candidateSelection = nil
        directConversion = nil
        guard !snapshotValue.rawBuffer.isEmpty,
              snapshotValue.cursorPosition > 0
        else {
            return snapshotValue
        }
        let end = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: snapshotValue.cursorPosition
        )
        snapshotValue.rawBuffer.removeSubrange(snapshotValue.rawBuffer.startIndex..<end)
        snapshotValue.cursorPosition = 0
        invalidateActiveSlowRequest(editedAt: 0)
        return snapshotValue
    }

    @discardableResult
    public func moveCursorLeft() -> Bool {
        candidateSelection = nil
        directConversion = nil
        guard snapshotValue.cursorPosition > 0 else {
            return false
        }
        snapshotValue.cursorPosition -= 1
        invalidateAutoChunksAffectedByCursor()
        return true
    }

    @discardableResult
    public func moveCursorRight() -> Bool {
        candidateSelection = nil
        directConversion = nil
        guard snapshotValue.cursorPosition < snapshotValue.rawBuffer.count else {
            return false
        }
        snapshotValue.cursorPosition += 1
        invalidateAutoChunksAffectedByCursor()
        return true
    }

    @discardableResult
    public func moveCursorToStart() -> Bool {
        candidateSelection = nil
        directConversion = nil
        guard snapshotValue.cursorPosition != 0 else {
            return false
        }
        snapshotValue.cursorPosition = 0
        invalidateAutoChunksAffectedByCursor()
        return true
    }

    @discardableResult
    public func moveCursorToEnd() -> Bool {
        candidateSelection = nil
        directConversion = nil
        guard snapshotValue.cursorPosition != snapshotValue.rawBuffer.count else {
            return false
        }
        snapshotValue.cursorPosition = snapshotValue.rawBuffer.count
        invalidateAutoChunksAffectedByCursor()
        return true
    }

    /// Invalidates all in-flight and queued conversion requests while keeping the
    /// current raw buffer and cursor position intact (used on configuration reload).
    public func invalidatePendingConversions() {
        invalidatePendingSlowRequests()
    }

    @discardableResult
    public func clear() -> TyperetInputSnapshot {
        candidateSelection = nil
        directConversion = nil
        activeRequest = nil
        queuedRequests.removeAll()
        snapshotValue = TyperetInputSnapshot(activeSlowRequestID: allocateSlowRequestID())
        return snapshotValue
    }

    public func enqueueAutoChunkSplit(
        leadingWhitespace: String,
        match: TyperetAutoChunkSplitMatch
    ) -> (request: TyperetConversionRequest, startedImmediately: Bool)? {
        guard !hasLocalConversionPreview,
              snapshotValue.cursorPosition == snapshotValue.rawBuffer.count,
              !match.conversionRawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        let suffix = unlockedRawSuffix
        let fullPrefix = leadingWhitespace + match.rawPrefix
        guard !fullPrefix.isEmpty,
              suffix.hasPrefix(fullPrefix),
              suffix.count > fullPrefix.count
        else {
            return nil
        }
        let id = allocateSlowRequestID()
        let request = TyperetConversionRequest(
            id: id,
            rawPrefix: fullPrefix,
            rawInput: match.conversionRawInput,
            leadingWhitespace: leadingWhitespace,
            trailingWhitespace: match.trailingWhitespace,
            kind: .autoChunk
        )
        if activeRequest == nil {
            activeRequest = request
            snapshotValue.activeSlowRequestID = id
            snapshotValue.activeSlowRawInput = request.rawPrefix
            return (request, true)
        }
        queuedRequests.append(request)
        return (request, false)
    }

    public func enqueueFinalEnterRequest() -> (request: TyperetConversionRequest?, alreadyPending: Bool) {
        guard !snapshotValue.rawBuffer.isEmpty else {
            return (nil, false)
        }
        let suffix = unlockedRawSuffix
        if suffix.isEmpty {
            if let lastIndex = queuedRequests.indices.last,
               queuedRequests[lastIndex].kind == .autoChunk {
                queuedRequests[lastIndex].kind = .finalEnter
            }
            return (nil, hasPendingConversion)
        }
        let trimmedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSuffix.isEmpty else {
            if hasPendingConversion {
                let id = allocateSlowRequestID()
                let whitespaceRequest = TyperetConversionRequest(
                    id: id,
                    rawPrefix: suffix,
                    rawInput: "",
                    leadingWhitespace: suffix,
                    trailingWhitespace: "",
                    kind: .directWhitespace
                )
                queuedRequests.append(whitespaceRequest)
                return (nil, true)
            }
            return (nil, false)
        }

        let (leadingWhitespace, conversionInput) = Self.splitLeadingWhitespace(suffix)
        let id = allocateSlowRequestID()
        let request = TyperetConversionRequest(
            id: id,
            rawPrefix: suffix,
            rawInput: conversionInput,
            leadingWhitespace: leadingWhitespace,
            trailingWhitespace: "",
            kind: .finalEnter
        )
        if activeRequest == nil {
            activeRequest = request
            snapshotValue.activeSlowRequestID = id
            snapshotValue.activeSlowRawInput = request.rawPrefix
            return (request, false)
        }
        queuedRequests.append(request)
        return (nil, true)
    }

    public func activeSlowRequestForCurrentInput() -> (id: Int, rawInput: String)? {
        guard let active = activeRequest,
              active.kind == .finalEnter,
              active.rawPrefix == snapshotValue.rawBuffer
        else {
            return nil
        }
        return (active.id, active.rawPrefix)
    }

    @discardableResult
    public func completeConversionRequest(
        id: Int,
        rawPrefix: String,
        commitText: String,
        preserveRawText: Bool = false
    ) -> (decision: TyperetEnterDecision, nextRequest: TyperetConversionRequest?)? {
        guard !hasLocalConversionPreview,
              let active = activeRequest,
              active.id == id,
              active.rawPrefix == rawPrefix
        else {
            return nil
        }
        guard snapshotValue.rawBuffer.hasPrefix(rawPrefix) else {
            clearActiveSlowRequest()
            return nil
        }
        let fullCommitText: String
        if active.kind == .directWhitespace || preserveRawText {
            fullCommitText = active.rawPrefix
        } else {
            guard let normalizedCommitText = normalizedResult(commitText) else {
                clearActiveSlowRequest()
                return nil
            }
            fullCommitText = active.leadingWhitespace + normalizedCommitText + active.trailingWhitespace
        }
        removeRawPrefix(rawPrefix)
        let next = promoteNextQueuedRequest()
        return (
            TyperetEnterDecision(commitText: fullCommitText),
            next
        )
    }

    public func cancelSlowRequest(id: Int, rawInput: String) {
        _ = failConversionRequest(id: id, rawPrefix: rawInput)
    }

    @discardableResult
    public func failConversionRequest(id: Int, rawPrefix: String) -> Bool {
        guard let active = activeRequest,
              active.id == id,
              (active.rawPrefix == rawPrefix || active.rawInput == rawPrefix)
        else {
            return false
        }
        clearActiveSlowRequest()
        return true
    }

    public func enterDecision() -> TyperetEnterDecision? {
        let commitText = selectedCandidateText ?? directConversionText ?? snapshotValue.rawBuffer
        guard !commitText.isEmpty else {
            return nil
        }
        return TyperetEnterDecision(commitText: commitText)
    }

    public func markdownDirectPrefixCommitText(
        isLineStart: Bool,
        isCheckboxContinuation: Bool
    ) -> String? {
        guard snapshotValue.cursorPosition == snapshotValue.rawBuffer.count else {
            return nil
        }
        return Self.markdownDirectPrefixCommitText(
            for: snapshotValue.rawBuffer,
            isLineStart: isLineStart,
            isCheckboxContinuation: isCheckboxContinuation
        )
    }

    @discardableResult
    public func commitMarkdownDirectPrefixAndClear(
        isLineStart: Bool,
        isCheckboxContinuation: Bool
    ) -> TyperetEnterDecision? {
        guard let commitText = markdownDirectPrefixCommitText(
            isLineStart: isLineStart,
            isCheckboxContinuation: isCheckboxContinuation
        ) else {
            return nil
        }
        _ = clear()
        return TyperetEnterDecision(commitText: commitText)
    }

    public func displayText() -> String {
        selectedCandidateText ?? directConversionText ?? snapshotValue.rawBuffer
    }

    public func displayCursorUTF16Offset() -> Int {
        if let previewText = selectedCandidateText ?? directConversionText {
            return previewText.utf16.count
        }
        let cursor = snapshotValue.rawBuffer.index(
            snapshotValue.rawBuffer.startIndex,
            offsetBy: snapshotValue.cursorPosition
        )
        return snapshotValue.rawBuffer[..<cursor].utf16.count
    }

    private func allocateSlowRequestID() -> Int {
        let id = nextSlowRequestID
        nextSlowRequestID += 1
        return id
    }

    private func clearActiveSlowRequest() {
        activeRequest = nil
        queuedRequests.removeAll()
        snapshotValue.activeSlowRequestID = allocateSlowRequestID()
        snapshotValue.activeSlowRawInput = nil
    }

    private func invalidatePendingSlowRequests() {
        if activeRequest != nil || !queuedRequests.isEmpty || snapshotValue.activeSlowRawInput != nil {
            clearActiveSlowRequest()
        }
    }

    private func invalidateActiveSlowRequest(editedAt editOffset: Int) {
        guard let active = activeRequest else {
            queuedRequests.removeAll()
            return
        }
        let allChunks = [active] + queuedRequests
        let chars = Array(snapshotValue.rawBuffer)

        // Precompute each chunk's end offset and the nearest subsequent finalEnter
        // boundary so typing *after* an already-queued Enter cannot retroactively
        // invalidate an earlier auto-chunk (e.g. `a.b.` -> Enter -> type `c`).
        var chunkStarts: [Int] = []
        var chunkEnds: [Int] = []
        chunkStarts.reserveCapacity(allChunks.count)
        chunkEnds.reserveCapacity(allChunks.count)
        var cursor = 0
        for chunk in allChunks {
            chunkStarts.append(cursor)
            cursor += chunk.rawPrefix.count
            chunkEnds.append(cursor)
        }

        // Single O(n) reverse pass to precompute the nearest subsequent non-autoChunk
        // commit boundary for every chunk so per-chunk validation is O(1).
        var nextFrozenEnd = Array(repeating: Int?.none, count: allChunks.count)
        var nearestFrozen: Int?
        for idx in stride(from: allChunks.count - 1, through: 0, by: -1) {
            nextFrozenEnd[idx] = nearestFrozen
            if allChunks[idx].kind != .autoChunk {
                nearestFrozen = chunkEnds[idx]
            }
        }

        // First validate active chunk; if invalid, clear everything.
        guard isChunkStillValid(
            at: 0,
            allChunks: allChunks,
            chunkStarts: chunkStarts,
            chunkEnds: chunkEnds,
            nextFrozenEnd: nextFrozenEnd,
            bufferChars: chars,
            editedAt: editOffset
        ) else {
            clearActiveSlowRequest()
            return
        }

        var validQueued: [TyperetConversionRequest] = []
        for idx in 1..<allChunks.count {
            if isChunkStillValid(
                at: idx,
                allChunks: allChunks,
                chunkStarts: chunkStarts,
                chunkEnds: chunkEnds,
                nextFrozenEnd: nextFrozenEnd,
                bufferChars: chars,
                editedAt: editOffset
            ) {
                validQueued.append(allChunks[idx])
            } else {
                break
            }
        }
        queuedRequests = validQueued
    }

    private func isChunkStillValid(
        at index: Int,
        allChunks: [TyperetConversionRequest],
        chunkStarts: [Int],
        chunkEnds: [Int],
        nextFrozenEnd: [Int?],
        bufferChars: [Character],
        editedAt editOffset: Int
    ) -> Bool {
        let chunk = allChunks[index]
        let start = chunkStarts[index]
        let end = chunkEnds[index]
        guard end <= bufferChars.count else {
            return false
        }
        // Only check prefix bytes when the edit could have touched [start, end).
        if editOffset < end {
            let slice = String(bufferChars[start..<end])
            guard slice == chunk.rawPrefix else {
                return false
            }
        }
        guard chunk.kind == .autoChunk else {
            return true
        }
        let frozenEnd = nextFrozenEnd[index]
        let scopeEnd = frozenEnd.map { min(bufferChars.count, $0) } ?? bufferChars.count
        guard scopeEnd > end else {
            return false
        }
        // Typing after a subsequent frozen Enter boundary cannot invalidate this chunk.
        if frozenEnd != nil && editOffset >= scopeEnd {
            return true
        }
        // ModernBERT boundary splits always require a >=10 char right-context tail,
        // so edits strictly past the split boundary leave the committed chunk intact,
        // while any edit touching or preceding `end` invalidates it conservatively.
        return editOffset > end
    }

    private static func splitLeadingWhitespace(_ text: String) -> (leadingWhitespace: String, body: String) {
        let leadingCount = text.prefix(while: { $0.isWhitespace }).count
        guard leadingCount > 0 else {
            return ("", text)
        }
        return (String(text.prefix(leadingCount)), String(text.dropFirst(leadingCount)))
    }

    private func invalidateAutoChunksAffectedByCursor() {
        guard let active = activeRequest else {
            return
        }
        if active.kind == .autoChunk && snapshotValue.cursorPosition < active.rawPrefix.count {
            clearActiveSlowRequest()
            return
        }
        var offset = active.rawPrefix.count
        var validQueued: [TyperetConversionRequest] = []
        for queued in queuedRequests {
            let nextOffset = offset + queued.rawPrefix.count
            if queued.kind == .autoChunk && snapshotValue.cursorPosition < nextOffset {
                break
            }
            validQueued.append(queued)
            offset = nextOffset
        }
        queuedRequests = validQueued
    }

    private func removeRawPrefix(_ rawPrefix: String) {
        snapshotValue.rawBuffer.removeFirst(rawPrefix.count)
        snapshotValue.cursorPosition = max(0, snapshotValue.cursorPosition - rawPrefix.count)
        if activeRequest?.rawPrefix == rawPrefix {
            activeRequest = nil
        }
    }

    private func promoteNextQueuedRequest() -> TyperetConversionRequest? {
        while !queuedRequests.isEmpty {
            let next = queuedRequests.removeFirst()
            if snapshotValue.rawBuffer.hasPrefix(next.rawPrefix) {
                activeRequest = next
                snapshotValue.activeSlowRequestID = next.id
                snapshotValue.activeSlowRawInput = next.rawPrefix
                return next
            }
            queuedRequests.removeAll()
        }
        snapshotValue.activeSlowRequestID = allocateSlowRequestID()
        snapshotValue.activeSlowRawInput = nil
        return nil
    }

    private func normalizedResult(_ result: String) -> String? {
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func markdownDirectPrefixCommitText(
        for rawInput: String,
        isLineStart: Bool,
        isCheckboxContinuation: Bool
    ) -> String? {
        if isLineStart {
            switch rawInput {
            case "# ", "## ", "### ", "- ", "* ", "> ", "1. ":
                return rawInput
            default:
                break
            }
        }
        if isCheckboxContinuation, rawInput == "[ ] " {
            return rawInput
        }
        return nil
    }

    public static func isDirectCommandTokenContext(beforeCursor: String) -> Bool {
        guard let linePrefix = beforeCursor.components(separatedBy: .newlines).last else {
            return false
        }
        let tokenStart = linePrefix.lastIndex(where: { $0.isWhitespace })
            .map { linePrefix.index(after: $0) } ?? linePrefix.startIndex
        guard tokenStart < linePrefix.endIndex else {
            return false
        }
        let token = linePrefix[tokenStart...]
        guard let first = token.first,
              first == "/" || first == "$" || first == "@"
        else {
            return false
        }
        return !token.dropFirst().contains { $0.isWhitespace || $0.isNewline }
    }

    public static func isDirectCommandTokenBoundary(beforePrefix: String) -> Bool {
        beforePrefix.isEmpty || beforePrefix.last?.isWhitespace == true
    }

    public static func shouldEndDirectCommandForwarding(after text: String) -> Bool {
        text.contains { $0.isWhitespace || $0.isNewline }
    }
}
