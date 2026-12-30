import Foundation

public struct TyperetAppContext: Equatable, Sendable {
    public static let defaultValueLimit = 500

    public var windowTitle: String?
    public var focusedRole: String?
    public var focusedSubrole: String?
    public var placeholder: String?
    public var description: String?
    public var document: String?

    public init(
        windowTitle: String? = nil,
        focusedRole: String? = nil,
        focusedSubrole: String? = nil,
        placeholder: String? = nil,
        description: String? = nil,
        document: String? = nil,
        valueLimit: Int = Self.defaultValueLimit
    ) {
        self.windowTitle = Self.normalized(windowTitle, limit: valueLimit)
        self.focusedRole = Self.normalized(focusedRole, limit: valueLimit)
        self.focusedSubrole = Self.normalized(focusedSubrole, limit: valueLimit)
        self.placeholder = Self.normalized(placeholder, limit: valueLimit)
        self.description = Self.normalized(description, limit: valueLimit)
        self.document = Self.normalized(document, limit: valueLimit)
    }

    public var isEmpty: Bool {
        windowTitle == nil
            && focusedRole == nil
            && focusedSubrole == nil
            && placeholder == nil
            && description == nil
            && document == nil
    }

    public static func isSecureTextInput(role: String?, subrole: String?) -> Bool {
        [role, subrole]
            .compactMap { normalized($0, limit: defaultValueLimit) }
            .contains { value in
                value == "AXSecureTextField"
                    || value.localizedCaseInsensitiveContains("secure")
                        && value.localizedCaseInsensitiveContains("text")
            }
    }

    private static func normalized(_ value: String?, limit: Int) -> String? {
        guard let value else {
            return nil
        }
        let oneLine = value
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oneLine.isEmpty else {
            return nil
        }
        let limit = max(0, limit)
        guard limit > 0, oneLine.count > limit else {
            return oneLine
        }
        return String(oneLine.prefix(limit)) + "..."
    }
}

public struct TyperetEditingContext: Equatable, Sendable {
    public static let defaultBeforeLimit = 80
    public static let defaultAfterLimit = 80
    public static let defaultSelectedLimit = 800

    public var appName: String?
    public var appContext: TyperetAppContext
    public var hasCursorContext: Bool
    public var before: String
    public var selected: String
    public var after: String
    public var beforeTruncated: Bool
    public var selectedTruncated: Bool
    public var afterTruncated: Bool
    public var screenTerms: [String]

    public init(
        appName: String? = nil,
        appContext: TyperetAppContext = TyperetAppContext(),
        hasCursorContext: Bool = false,
        before: String = "",
        selected: String = "",
        after: String = "",
        beforeTruncated: Bool = false,
        selectedTruncated: Bool = false,
        afterTruncated: Bool = false,
        screenTerms: [String] = []
    ) {
        self.appName = Self.normalized(appName)
        self.appContext = appContext
        self.hasCursorContext = hasCursorContext
        self.before = before
        self.selected = selected
        self.after = after
        self.beforeTruncated = beforeTruncated
        self.selectedTruncated = selectedTruncated
        self.afterTruncated = afterTruncated
        self.screenTerms = screenTerms
    }

    public var hasTextContext: Bool {
        !before.isEmpty || !selected.isEmpty || !after.isEmpty
    }

    public var isEmpty: Bool {
        appName == nil && appContext.isEmpty && !hasTextContext && screenTerms.isEmpty
    }

    public func withScreenTerms(_ screenTerms: [String]) -> TyperetEditingContext {
        TyperetEditingContext(
            appName: appName,
            appContext: appContext,
            hasCursorContext: hasCursorContext,
            before: before,
            selected: selected,
            after: after,
            beforeTruncated: beforeTruncated,
            selectedTruncated: selectedTruncated,
            afterTruncated: afterTruncated,
            screenTerms: screenTerms
        )
    }

    public func updatingForChunk(
        committedPrefix: String,
        includeAfter: Bool,
        beforeLimit: Int = Self.defaultBeforeLimit
    ) -> TyperetEditingContext {
        let limit = max(0, beforeLimit)
        let combinedBefore = before + committedPrefix
        let resolvedBefore: String
        let resolvedBeforeTruncated: Bool
        if limit == 0 || combinedBefore.isEmpty {
            resolvedBefore = ""
            resolvedBeforeTruncated = false
        } else if combinedBefore.count > limit {
            resolvedBefore = String(combinedBefore.suffix(limit))
            resolvedBeforeTruncated = true
        } else {
            resolvedBefore = combinedBefore
            resolvedBeforeTruncated = beforeTruncated
        }

        let resolvedSelected = committedPrefix.isEmpty ? selected : ""
        let resolvedSelectedTruncated = committedPrefix.isEmpty ? selectedTruncated : false
        let resolvedAfter = includeAfter ? after : ""
        let resolvedAfterTruncated = includeAfter ? afterTruncated : false
        let resolvedHasCursorContext = hasCursorContext
            || !resolvedBefore.isEmpty
            || !resolvedSelected.isEmpty
            || !resolvedAfter.isEmpty

        return TyperetEditingContext(
            appName: appName,
            appContext: appContext,
            hasCursorContext: resolvedHasCursorContext,
            before: resolvedBefore,
            selected: resolvedSelected,
            after: resolvedAfter,
            beforeTruncated: resolvedBeforeTruncated,
            selectedTruncated: resolvedSelectedTruncated,
            afterTruncated: resolvedAfterTruncated,
            screenTerms: screenTerms
        )
    }

    public static func forChunk(
        base: TyperetEditingContext?,
        committedPrefix: String,
        includeAfter: Bool,
        beforeLimit: Int = Self.defaultBeforeLimit
    ) -> TyperetEditingContext? {
        if base == nil && committedPrefix.isEmpty {
            return nil
        }
        let updated = (base ?? TyperetEditingContext()).updatingForChunk(
            committedPrefix: committedPrefix,
            includeAfter: includeAfter,
            beforeLimit: beforeLimit
        )
        return updated.isEmpty ? nil : updated
    }

    public func ftServerJSONObject() -> [String: Any]? {
        guard !isEmpty else {
            return nil
        }
        var object: [String: Any] = [:]
        if let appName {
            object["app_name"] = appName
        }
        if let windowTitle = appContext.windowTitle {
            object["window_title"] = windowTitle
        }
        if let focusedRole = appContext.focusedRole {
            object["focused_role"] = focusedRole
        }
        if let focusedSubrole = appContext.focusedSubrole {
            object["focused_subrole"] = focusedSubrole
        }
        if let placeholder = appContext.placeholder {
            object["placeholder"] = placeholder
        }
        if let description = appContext.description {
            object["description"] = description
        }
        if let document = appContext.document {
            object["document"] = document
        }
        if !before.isEmpty {
            object["before"] = before
            object["before_truncated"] = beforeTruncated
        }
        if !selected.isEmpty {
            object["selected"] = selected
            object["selected_truncated"] = selectedTruncated
        }
        if !after.isEmpty {
            object["after"] = after
            object["after_truncated"] = afterTruncated
        }
        if !screenTerms.isEmpty {
            object["screen_terms"] = screenTerms
        }
        return object.isEmpty ? nil : object
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}


public struct TyperetEditingContextRangePlan: Equatable, Sendable {
    public var beforeRange: NSRange?
    public var selectedRange: NSRange?
    public var afterRange: NSRange?
    public var beforeTruncated: Bool
    public var selectedTruncated: Bool
    public var afterTruncated: Bool
    public var usedMarkedRange: Bool

    public init(
        beforeRange: NSRange?,
        selectedRange: NSRange?,
        afterRange: NSRange?,
        beforeTruncated: Bool,
        selectedTruncated: Bool,
        afterTruncated: Bool,
        usedMarkedRange: Bool
    ) {
        self.beforeRange = beforeRange
        self.selectedRange = selectedRange
        self.afterRange = afterRange
        self.beforeTruncated = beforeTruncated
        self.selectedTruncated = selectedTruncated
        self.afterTruncated = afterTruncated
        self.usedMarkedRange = usedMarkedRange
    }
}

public struct TyperetEditingContextReplacementSnapshot: Equatable, Sendable {
    public var range: NSRange
    public var documentLength: Int

    public init(range: NSRange, documentLength: Int) {
        self.range = range
        self.documentLength = max(0, documentLength)
    }

    public func originalDocumentAnchor(
        currentDocumentLength: Int,
        markedRange: NSRange
    ) -> NSRange? {
        guard range.length > 0,
              range.location != NSNotFound,
              range.length != NSNotFound,
              range.location <= documentLength,
              range.length <= documentLength - range.location,
              let marked = TyperetEditingContextPlanner.validRange(markedRange),
              marked.location == range.location
        else {
            return nil
        }

        let markedDocumentLength = documentLength - range.length + marked.length
        guard currentDocumentLength == documentLength,
              currentDocumentLength != markedDocumentLength
        else {
            return nil
        }
        return range
    }
}

public struct TyperetEditingContextPlanner: Equatable, Sendable {
    public var beforeLimit: Int
    public var afterLimit: Int
    public var selectedLimit: Int

    public init(
        beforeLimit: Int = TyperetEditingContext.defaultBeforeLimit,
        afterLimit: Int = TyperetEditingContext.defaultAfterLimit,
        selectedLimit: Int = TyperetEditingContext.defaultSelectedLimit
    ) {
        self.beforeLimit = max(0, beforeLimit)
        self.afterLimit = max(0, afterLimit)
        self.selectedLimit = max(0, selectedLimit)
    }

    public func plan(
        documentLength: Int,
        markedRange: NSRange,
        selectedRange: NSRange
    ) -> TyperetEditingContextRangePlan? {
        plan(
            documentLength: documentLength,
            hasReliableDocumentLength: true,
            markedRange: markedRange,
            selectedRange: selectedRange
        )
    }

    public func planFromUnreliableDocumentLength(
        documentLength: Int,
        markedRange: NSRange,
        selectedRange: NSRange
    ) -> TyperetEditingContextRangePlan? {
        plan(
            documentLength: documentLength,
            hasReliableDocumentLength: false,
            markedRange: markedRange,
            selectedRange: selectedRange
        )
    }

    private func plan(
        documentLength: Int,
        hasReliableDocumentLength: Bool,
        markedRange: NSRange,
        selectedRange: NSRange
    ) -> TyperetEditingContextRangePlan? {
        let documentLength = max(0, documentLength)
        let marked = hasReliableDocumentLength
            ? Self.clampedRange(markedRange, documentLength: documentLength)
            : Self.validRange(markedRange)
        let selected = hasReliableDocumentLength
            ? Self.clampedRange(selectedRange, documentLength: documentLength)
            : Self.validRange(selectedRange)

        let anchor: NSRange
        let usedMarkedRange: Bool
        if let marked {
            anchor = marked
            usedMarkedRange = true
        } else if let selected {
            anchor = selected
            usedMarkedRange = false
        } else {
            return nil
        }

        let beforeStart = max(0, anchor.location - beforeLimit)
        let beforeLength = anchor.location - beforeStart
        let afterStart = anchor.upperBound
        let afterLength: Int
        let afterTruncated: Bool
        if hasReliableDocumentLength {
            afterLength = max(0, min(afterLimit, documentLength - afterStart))
            afterTruncated = afterStart + afterLength < documentLength
        } else {
            afterLength = afterLimit
            afterTruncated = false
        }

        let plannedSelected = selectedForContext(selected: selected, marked: marked)
        let selectedRange: NSRange?
        let selectedTruncated: Bool
        if let plannedSelected, selectedLimit > 0 {
            let length = min(plannedSelected.length, selectedLimit)
            selectedRange = length > 0 ? NSRange(location: plannedSelected.location, length: length) : nil
            selectedTruncated = plannedSelected.length > selectedLimit
        } else {
            selectedRange = nil
            selectedTruncated = false
        }

        return TyperetEditingContextRangePlan(
            beforeRange: beforeLength > 0 ? NSRange(location: beforeStart, length: beforeLength) : nil,
            selectedRange: selectedRange,
            afterRange: afterLength > 0 ? NSRange(location: afterStart, length: afterLength) : nil,
            beforeTruncated: beforeStart > 0,
            selectedTruncated: selectedTruncated,
            afterTruncated: afterTruncated,
            usedMarkedRange: usedMarkedRange
        )
    }

    public static func validRange(_ range: NSRange) -> NSRange? {
        guard range.location != NSNotFound,
              range.length != NSNotFound,
              range.location >= 0,
              range.length >= 0
        else {
            return nil
        }
        return range
    }

    public static func clampedRange(_ range: NSRange, documentLength: Int) -> NSRange? {
        guard range.location != NSNotFound,
              range.length != NSNotFound,
              range.location >= 0,
              range.length >= 0,
              range.location <= documentLength
        else {
            return nil
        }
        let availableLength = documentLength - range.location
        return NSRange(location: range.location, length: min(range.length, availableLength))
    }

    public static func largestReadableLength(
        requestedLength: Int,
        isReadable: (Int) -> Bool
    ) -> Int {
        let requestedLength = max(0, requestedLength)
        guard requestedLength > 0 else {
            return 0
        }
        if isReadable(requestedLength) {
            return requestedLength
        }

        var best = 0
        var lower = 1
        var upper = requestedLength - 1
        while lower <= upper {
            let middle = (lower + upper) / 2
            if isReadable(middle) {
                best = middle
                lower = middle + 1
            } else {
                upper = middle - 1
            }
        }
        return best
    }

    public static func resolveAfterContext(
        plannedAfter: String,
        alternateAfter: String,
        rawInput: String
    ) -> (text: String, usedFallback: Bool) {
        if !rawInput.isEmpty, !alternateAfter.isEmpty {
            // When the client's string(from:) includes marked text at marked.location,
            // alternateAfter is either a truncated prefix of rawInput (when rawInput.count >= afterLimit)
            // or starts with rawInput. Prefer plannedAfter (anchored at marked.upperBound) so
            // unconverted romaji never leaks into after context.
            if rawInput.hasPrefix(alternateAfter) {
                return (plannedAfter, false)
            }
            if alternateAfter.hasPrefix(rawInput) {
                if !plannedAfter.isEmpty {
                    return (plannedAfter, false)
                }
                let stripped = String(alternateAfter.dropFirst(rawInput.count))
                return (stripped, !stripped.isEmpty)
            }
        }
        if !alternateAfter.isEmpty {
            return (alternateAfter, true)
        }
        return (plannedAfter, false)
    }

    private func selectedForContext(selected: NSRange?, marked: NSRange?) -> NSRange? {
        guard let selected, selected.length > 0 else {
            return nil
        }
        guard let marked else {
            return selected
        }
        return Self.rangesOverlap(selected, marked) ? nil : selected
    }

    private static func rangesOverlap(_ lhs: NSRange, _ rhs: NSRange) -> Bool {
        lhs.location < rhs.upperBound && rhs.location < lhs.upperBound
    }
}
