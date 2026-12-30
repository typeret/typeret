import Foundation
import InputMethodKit
import ApplicationServices
import TyperetInputMethodCore

struct TyperetEditingContextReader: Sendable {
    private static var didRequestAccessibilityTrust = false
    private static let axMessagingTimeout: Float = 0.1
    private static let axFocusRetryDelay: TimeInterval = 0.02

    var planner: TyperetEditingContextPlanner

    init(planner: TyperetEditingContextPlanner = TyperetEditingContextPlanner()) {
        self.planner = planner
    }

    func source(from client: IMKTextInput) -> TyperetEditingContextClientSource {
        clientSource(client)
    }

    func readAppMetadata(source: TyperetEditingContextClientSource) -> TyperetAccessibilityMetadata? {
        readAccessibilityMetadata(source: source)
    }

    func readCursorContext(
        from client: IMKTextInput,
        rawInput: String,
        appContext: TyperetAppContext = TyperetAppContext(),
        source providedSource: TyperetEditingContextClientSource? = nil,
        replacementSnapshot: TyperetEditingContextReplacementSnapshot? = nil
    ) -> TyperetEditingContext? {
        readCursorContextResult(
            from: client,
            rawInput: rawInput,
            appContext: appContext,
            source: providedSource,
            replacementSnapshot: replacementSnapshot
        )
    }

    func readMarkdownBeforeContext(from client: IMKTextInput, rawInput: String) -> String? {
        let documentLength = max(0, Int(client.length()))
        let markedRange = client.markedRange()
        let selectedRange = client.selectedRange()
        guard let plan = plan(
            documentLength: documentLength,
            markedRange: markedRange,
            selectedRange: selectedRange
        ) else {
            return nil
        }
        return beforeString(
            from: plan.beforeRange,
            rawInput: rawInput,
            shouldStripMarkedSuffix: shouldStripMarkedSuffix(
                plan: plan,
                markedRange: markedRange,
                selectedRange: selectedRange
            ),
            client: client
        )
    }

    func readBracketTarget(
        from client: IMKTextInput,
        scanLimit: Int = TyperetBracketReplacer.defaultScanLimit
    ) -> TyperetBracketTarget? {
        let selectedRange = client.selectedRange()
        return TyperetBracketReplacer.resolveTarget(
            selectedRange: selectedRange,
            readSubstring: { range in
                readExactText(from: range, client: client)
            },
            readBefore: { endLocation, maxLength in
                readBeforeBracketText(
                    endLocation: endLocation,
                    maxLength: maxLength,
                    client: client
                )
            },
            readAfter: { startLocation, maxLength in
                readAfterBracketText(
                    startLocation: startLocation,
                    maxLength: maxLength,
                    client: client
                )
            },
            scanLimit: scanLimit
        )
    }

    func readExactText(from range: NSRange, client: IMKTextInput) -> String? {
        guard range.location != NSNotFound,
              range.length != NSNotFound,
              range.length > 0
        else {
            return nil
        }
        var actualRange = NSRange(location: NSNotFound, length: 0)
        if let text = client.string(from: range, actualRange: &actualRange),
           text.utf16.count == range.length {
            if actualRange.location == NSNotFound || actualRange == range {
                return text
            }
        }
        if let text = client.attributedSubstring(from: range)?.string,
           text.utf16.count == range.length {
            return text
        }
        return nil
    }

    private func readBeforeBracketText(
        endLocation: Int,
        maxLength: Int,
        client: IMKTextInput
    ) -> (location: Int, text: String)? {
        let requested = min(endLocation, maxLength)
        guard requested > 0 else {
            return nil
        }
        var readableTexts: [Int: String] = [:]
        var unreadableLengths = Set<Int>()
        func readableSuffix(length: Int) -> String? {
            guard length > 0 && length <= endLocation else {
                return nil
            }
            if let text = readableTexts[length] {
                return text
            }
            if unreadableLengths.contains(length) {
                return nil
            }
            let candidateRange = NSRange(location: endLocation - length, length: length)
            guard let text = readExactText(from: candidateRange, client: client) else {
                unreadableLengths.insert(length)
                return nil
            }
            readableTexts[length] = text
            return text
        }

        let length = TyperetEditingContextPlanner.largestReadableLength(
            requestedLength: requested
        ) { length in
            readableSuffix(length: length) != nil
        }
        guard length > 0, let text = readableSuffix(length: length) else {
            return nil
        }
        return (location: endLocation - length, text: text)
    }

    private func readAfterBracketText(
        startLocation: Int,
        maxLength: Int,
        client: IMKTextInput
    ) -> String? {
        guard startLocation >= 0, maxLength > 0 else {
            return nil
        }
        var readableTexts: [Int: String] = [:]
        var unreadableLengths = Set<Int>()
        func readablePrefix(length: Int) -> String? {
            guard length > 0 else {
                return nil
            }
            if let text = readableTexts[length] {
                return text
            }
            if unreadableLengths.contains(length) {
                return nil
            }
            let candidateRange = NSRange(location: startLocation, length: length)
            guard let text = readExactText(from: candidateRange, client: client) else {
                unreadableLengths.insert(length)
                return nil
            }
            readableTexts[length] = text
            return text
        }

        let length = TyperetEditingContextPlanner.largestReadableLength(
            requestedLength: maxLength
        ) { length in
            readablePrefix(length: length) != nil
        }
        guard length > 0 else {
            return nil
        }
        return readablePrefix(length: length)
    }

    private func readCursorContextResult(
        from client: IMKTextInput,
        rawInput: String,
        appContext: TyperetAppContext,
        source providedSource: TyperetEditingContextClientSource?,
        replacementSnapshot: TyperetEditingContextReplacementSnapshot?
    ) -> TyperetEditingContext? {
        let documentLength = max(0, Int(client.length()))
        let markedRange = client.markedRange()
        let selectedRange = client.selectedRange()
        let replacementAnchor = replacementSnapshot?.originalDocumentAnchor(
            currentDocumentLength: documentLength,
            markedRange: markedRange
        )
        let contextMarkedRange = replacementAnchor ?? markedRange
        let source = providedSource ?? clientSource(client)
        guard let plan = plan(
            documentLength: documentLength,
            markedRange: contextMarkedRange,
            selectedRange: selectedRange
        ) else {
            TyperetLogger.shared.debug(
                event: "context.plan_unavailable",
                component: "context",
                client: source,
                data: [
                    "document_len": documentLength,
                    "marked_range": rangeData(markedRange),
                    "selected_range": rangeData(selectedRange)
                ]
            )
            return nil
        }

        let context = TyperetEditingContext(
            appName: source.appName,
            appContext: appContext,
            hasCursorContext: true,
            before: beforeString(
                from: plan.beforeRange,
                rawInput: rawInput,
                shouldStripMarkedSuffix: shouldStripMarkedSuffix(
                    plan: plan,
                    markedRange: contextMarkedRange,
                    selectedRange: selectedRange
                ),
                client: client
            ),
            selected: string(from: plan.selectedRange, client: client),
            after: afterString(
                from: plan,
                markedRange: markedRange,
                rawInput: rawInput,
                usedReplacementAnchor: replacementAnchor != nil,
                client: client
            ),
            beforeTruncated: plan.beforeTruncated,
            selectedTruncated: plan.selectedTruncated,
            afterTruncated: plan.afterTruncated
        )
        if context.hasTextContext {
            TyperetLogger.shared.debug(
                event: "context.cursor_read",
                component: "context",
                client: source,
                data: cursorReadData(
                    documentLength: documentLength,
                    markedRange: markedRange,
                    selectedRange: selectedRange,
                    plan: plan,
                    context: context
                )
            )
        } else {
            TyperetLogger.shared.debug(
                event: "context.cursor_empty",
                component: "context",
                client: source,
                data: cursorReadData(
                    documentLength: documentLength,
                    markedRange: markedRange,
                    selectedRange: selectedRange,
                    plan: plan,
                    context: context
                )
            )
        }
        return context
    }

    private func plan(
        documentLength: Int,
        markedRange: NSRange,
        selectedRange: NSRange
    ) -> TyperetEditingContextRangePlan? {
        planner.plan(
            documentLength: documentLength,
            markedRange: markedRange,
            selectedRange: selectedRange
        ) ?? planner.planFromUnreliableDocumentLength(
            documentLength: documentLength,
            markedRange: markedRange,
            selectedRange: selectedRange
        )
    }

    private func string(from range: NSRange?, client: IMKTextInput) -> String {
        guard let range, range.length > 0 else {
            return ""
        }
        var readableTexts: [Int: String] = [:]
        var unreadableLengths = Set<Int>()
        func readableText(length: Int) -> String? {
            guard length > 0 else {
                return nil
            }
            if let text = readableTexts[length] {
                return text
            }
            if unreadableLengths.contains(length) {
                return nil
            }
            let candidateRange = NSRange(location: range.location, length: length)
            let text = stringExactly(from: candidateRange, client: client)
            guard !text.isEmpty else {
                unreadableLengths.insert(length)
                return nil
            }
            readableTexts[length] = text
            return text
        }

        let length = TyperetEditingContextPlanner.largestReadableLength(
            requestedLength: range.length
        ) { length in
            readableText(length: length) != nil
        }
        guard length > 0, let text = readableText(length: length) else {
            return ""
        }

        let usedRange = NSRange(location: range.location, length: length)
        if usedRange != range {
            TyperetLogger.shared.debug(
                event: "context.substring_fallback",
                component: "context",
                data: [
                    "requested_range": rangeData(range),
                    "used_range": rangeData(usedRange),
                    "text_len": text.count
                ]
            )
        }
        return text
    }

    private func beforeString(
        from range: NSRange?,
        rawInput: String,
        shouldStripMarkedSuffix: Bool,
        client: IMKTextInput
    ) -> String {
        var before = string(from: range, client: client)
        if shouldStripMarkedSuffix, !rawInput.isEmpty, before.hasSuffix(rawInput) {
            before.removeLast(rawInput.count)
            TyperetLogger.shared.debug(
                event: "context.before_stripped_marked_text",
                component: "context",
                data: ["raw_len": rawInput.count]
            )
        }
        return before
    }

    private func shouldStripMarkedSuffix(
        plan: TyperetEditingContextRangePlan,
        markedRange: NSRange,
        selectedRange: NSRange
    ) -> Bool {
        guard plan.usedMarkedRange,
              let marked = TyperetEditingContextPlanner.validRange(markedRange),
              let selected = TyperetEditingContextPlanner.validRange(selectedRange)
        else {
            return false
        }
        return selected.location < marked.location
    }

    private func afterString(
        from plan: TyperetEditingContextRangePlan,
        markedRange: NSRange,
        rawInput: String,
        usedReplacementAnchor: Bool,
        client: IMKTextInput
    ) -> String {
        let plannedAfter = string(from: plan.afterRange, client: client)
        if usedReplacementAnchor {
            return plannedAfter
        }
        guard plan.usedMarkedRange,
              let marked = TyperetEditingContextPlanner.validRange(markedRange),
              planner.afterLimit > 0
        else {
            return plannedAfter
        }

        let alternateRange = NSRange(location: marked.location, length: planner.afterLimit)
        let alternateAfter = string(from: alternateRange, client: client)
        let resolved = TyperetEditingContextPlanner.resolveAfterContext(
            plannedAfter: plannedAfter,
            alternateAfter: alternateAfter,
            rawInput: rawInput
        )
        if resolved.usedFallback {
            TyperetLogger.shared.debug(
                event: "context.after_fallback",
                component: "context",
                data: [
                    "requested_range": rangeData(plan.afterRange),
                    "used_range": rangeData(alternateRange),
                    "text_len": resolved.text.count
                ]
            )
        }
        return resolved.text
    }

    private func stringExactly(from range: NSRange, client: IMKTextInput) -> String {
        var actualRange = NSRange(location: NSNotFound, length: 0)
        if let text = client.string(from: range, actualRange: &actualRange), !text.isEmpty {
            return text
        }
        return client.attributedSubstring(from: range)?.string ?? ""
    }

    private func readAccessibilityMetadata(source: TyperetEditingContextClientSource) -> TyperetAccessibilityMetadata? {
        guard Self.hasAccessibilityTrust(source: source.description) else {
            return nil
        }
        let systemWide = AXUIElementCreateSystemWide()
        prepareAXElement(systemWide)
        let appElement = source.processIdentifier.map { pid -> AXUIElement in
            let element = AXUIElementCreateApplication(pid)
            prepareAXElement(element)
            return element
        }
        let appFocusedWindow = appElement.flatMap { copyFocusedAXElementAttribute($0, kAXFocusedWindowAttribute) }
        let focusedCandidates = focusedElementCandidates(
            systemWide: systemWide,
            appElement: appElement,
            expectedProcessIdentifier: source.processIdentifier
        )
        let focusedMetadata = bestFocusedMetadata(from: focusedCandidates)
        let focusedElement = focusedMetadata?.candidate.element
        let focusedWindow = focusedElement.flatMap { copyAXElementAttribute($0, kAXWindowAttribute) }
            ?? appFocusedWindow
        if let focusedWindow {
            prepareAXElement(focusedWindow)
        }
        guard let focusedElement else {
            let appContext = windowOnlyAppContext(
                focusedWindow: focusedWindow,
                appElement: appElement,
                fallbackTitle: source.appName
            )
            if !appContext.isEmpty {
                TyperetLogger.shared.debug(
                    event: "context.ax_metadata",
                    component: "context",
                    client: source,
                    data: [
                        "reason": "focused_element_unavailable",
                        "app_context": TyperetLogger.shared.appContextData(appContext)
                    ]
                )
            } else {
                TyperetLogger.shared.debug(
                    event: "context.ax_metadata_unavailable",
                    component: "context",
                    client: source,
                    data: [
                        "reason": "focused_element_unavailable",
                        "candidate_count": focusedCandidates.count
                    ]
                )
            }
            return TyperetAccessibilityMetadata(isSecure: false, appContext: appContext)
        }
        prepareAXElement(focusedElement)
        let role = focusedMetadata?.role
        let subrole = focusedMetadata?.subrole
        if TyperetAppContext.isSecureTextInput(role: role, subrole: subrole) {
            return TyperetAccessibilityMetadata(isSecure: true, appContext: TyperetAppContext())
        }
        guard role != nil || subrole != nil else {
            let appContext = windowOnlyAppContext(
                focusedWindow: focusedWindow,
                appElement: appElement,
                fallbackTitle: source.appName
            )
            if !appContext.isEmpty {
                TyperetLogger.shared.debug(
                    event: "context.ax_metadata",
                    component: "context",
                    client: source,
                    data: [
                        "reason": "role_unavailable",
                        "app_context": TyperetLogger.shared.appContextData(appContext)
                    ]
                )
            } else {
                TyperetLogger.shared.debug(
                    event: "context.ax_metadata_skipped",
                    component: "context",
                    client: source,
                    data: [
                        "reason": "role_unavailable",
                        "candidate_count": focusedCandidates.count
                    ]
                )
            }
            return TyperetAccessibilityMetadata(isSecure: false, appContext: appContext)
        }

        let appContext = TyperetAppContext(
            windowTitle: firstNonEmpty(
                focusedWindow.flatMap { copyAXTextAttribute($0, kAXTitleAttribute) },
                appElement.flatMap { copyAXTextAttribute($0, kAXTitleAttribute) },
                source.appName
            ),
            focusedRole: role,
            focusedSubrole: subrole,
            placeholder: copyAXTextAttribute(focusedElement, kAXPlaceholderValueAttribute),
            description: firstNonEmpty(
                copyAXTextAttribute(focusedElement, kAXDescriptionAttribute),
                copyAXTextAttribute(focusedElement, kAXHelpAttribute)
            ),
            document: firstNonEmpty(
                copyAXTextAttribute(focusedElement, kAXDocumentAttribute),
                copyAXTextAttribute(focusedElement, kAXURLAttribute),
                focusedWindow.flatMap { copyAXTextAttribute($0, kAXDocumentAttribute) },
                focusedWindow.flatMap { copyAXTextAttribute($0, kAXURLAttribute) },
                appElement.flatMap { copyAXTextAttribute($0, kAXDocumentAttribute) },
                appElement.flatMap { copyAXTextAttribute($0, kAXURLAttribute) }
            )
        )
        if !appContext.isEmpty {
            TyperetLogger.shared.debug(
                event: "context.ax_metadata",
                component: "context",
                client: source,
                data: [
                    "candidate": focusedMetadata?.candidate.name ?? NSNull(),
                    "candidate_count": focusedCandidates.count,
                    "missing_fields": TyperetLogger.shared.appContextMissingFields(appContext),
                    "app_context": TyperetLogger.shared.appContextData(appContext)
                ]
            )
        }
        return TyperetAccessibilityMetadata(isSecure: false, appContext: appContext)
    }

    private func focusedElementCandidates(
        systemWide: AXUIElement,
        appElement: AXUIElement?,
        expectedProcessIdentifier: pid_t?
    ) -> [TyperetAccessibilityCandidate] {
        var candidates: [TyperetAccessibilityCandidate] = []
        if let expectedProcessIdentifier,
           let focused = copyFocusedAXElementAttribute(systemWide, kAXFocusedUIElementAttribute) {
            var focusedPID: pid_t = 0
            if AXUIElementGetPid(focused, &focusedPID) == .success,
               focusedPID == expectedProcessIdentifier {
                candidates.append(TyperetAccessibilityCandidate(name: "system_focused", element: focused))
            }
        }
        if let focused = appElement.flatMap({ copyFocusedAXElementAttribute($0, kAXFocusedUIElementAttribute) }) {
            candidates.append(TyperetAccessibilityCandidate(name: "app_focused", element: focused))
        }
        return candidates
    }

    private func bestFocusedMetadata(
        from candidates: [TyperetAccessibilityCandidate]
    ) -> TyperetFocusedAccessibilityMetadata? {
        let metadata = candidates.compactMap { candidate -> TyperetFocusedAccessibilityMetadata? in
            prepareAXElement(candidate.element)
            let role = copyAXTextAttribute(candidate.element, kAXRoleAttribute)
            let subrole = copyAXTextAttribute(candidate.element, kAXSubroleAttribute)
            guard role != nil || subrole != nil else {
                return nil
            }
            return TyperetFocusedAccessibilityMetadata(
                candidate: candidate,
                role: role,
                subrole: subrole,
                hasSelectedTextRange: copyAXRangeAttribute(candidate.element, kAXSelectedTextRangeAttribute) != nil
            )
        }
        return metadata.enumerated().sorted { lhs, rhs in
            let lhsScore = focusedMetadataScore(lhs.element)
            let rhsScore = focusedMetadataScore(rhs.element)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.offset < rhs.offset
        }.first?.element
    }

    private func focusedMetadataScore(_ metadata: TyperetFocusedAccessibilityMetadata) -> Int {
        var score = 0
        if metadata.hasSelectedTextRange {
            score += 100
        }
        if let role = metadata.role,
           role.localizedCaseInsensitiveContains("text") {
            score += 50
        }
        if metadata.subrole != nil {
            score += 5
        }
        return score
    }

    private func windowOnlyAppContext(
        focusedWindow: AXUIElement?,
        appElement: AXUIElement?,
        fallbackTitle: String?
    ) -> TyperetAppContext {
        TyperetAppContext(
            windowTitle: firstNonEmpty(
                focusedWindow.flatMap { copyAXTextAttribute($0, kAXTitleAttribute) },
                appElement.flatMap { copyAXTextAttribute($0, kAXTitleAttribute) },
                fallbackTitle
            )
        )
    }

    private static func hasAccessibilityTrust(source: String) -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        if !didRequestAccessibilityTrust {
            didRequestAccessibilityTrust = true
            TyperetLogger.shared.debug(
                event: "context.ax_skipped",
                component: "context",
                data: [
                    "source": source,
                    "trusted": false
                ]
            )
            return false
        }
        TyperetLogger.shared.debug(
            event: "context.ax_unavailable",
            component: "context",
            data: [
                "source": source,
                "trusted": false
            ]
        )
        return false
    }

    private func copyAXElementAttribute(
        _ element: AXUIElement,
        _ attribute: String,
        timeout: Float = Self.axMessagingTimeout
    ) -> AXUIElement? {
        prepareAXElement(element, timeout: timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        let element = value as! AXUIElement
        prepareAXElement(element, timeout: timeout)
        return element
    }

    private func copyFocusedAXElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        if let value = copyAXElementAttribute(element, attribute) {
            return value
        }
        Thread.sleep(forTimeInterval: Self.axFocusRetryDelay)
        return copyAXElementAttribute(element, attribute)
    }

    private func copyAXTextAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        prepareAXElement(element)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value
        else {
            return nil
        }
        if let text = value as? String {
            return text
        }
        if let url = value as? URL {
            return url.absoluteString
        }
        return String(describing: value)
    }

    private func copyAXRangeAttribute(_ element: AXUIElement, _ attribute: String) -> NSRange? {
        prepareAXElement(element)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value,
              CFGetTypeID(axValue) == AXValueGetTypeID()
        else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue((axValue as! AXValue), .cfRange, &range) else {
            return nil
        }
        return NSRange(location: range.location, length: range.length)
    }

    private func prepareAXElement(
        _ element: AXUIElement,
        timeout: Float = Self.axMessagingTimeout
    ) {
        _ = AXUIElementSetMessagingTimeout(element, timeout)
    }

    private func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            guard let value,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                continue
            }
            return value
        }
        return nil
    }

    private func cursorReadData(
        documentLength: Int,
        markedRange: NSRange,
        selectedRange: NSRange,
        plan: TyperetEditingContextRangePlan,
        context: TyperetEditingContext
    ) -> [String: Any] {
        [
            "source": "imk",
            "document_len": documentLength,
            "marked_range": rangeData(markedRange),
            "selected_range": rangeData(selectedRange),
            "before_range": rangeData(plan.beforeRange),
            "planned_selected_range": rangeData(plan.selectedRange),
            "after_range": rangeData(plan.afterRange),
            "context": TyperetLogger.shared.editingContextData(context)
        ]
    }

    private func rangeData(_ range: NSRange?) -> Any {
        guard let range else {
            return NSNull()
        }
        return [
            "location": range.location,
            "length": range.length
        ]
    }

    private func clientSource(_ client: IMKTextInput) -> TyperetEditingContextClientSource {
        let bundle = client.bundleIdentifier() ?? "unknown"
        let runningApplication = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        let pid = runningApplication?.processIdentifier
        let appName = runningApplication?.localizedName ?? fallbackAppName(bundleIdentifier: bundle)
        return TyperetEditingContextClientSource(
            appName: appName,
            bundleIdentifier: bundle,
            processIdentifier: pid
        )
    }

    private func fallbackAppName(bundleIdentifier: String) -> String? {
        guard bundleIdentifier != "unknown" else {
            return nil
        }
        if let bundle = Bundle(identifier: bundleIdentifier) {
            let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            return displayName ?? bundleName ?? bundleIdentifier
        }
        return bundleIdentifier
    }
}

struct TyperetEditingContextClientSource: CustomStringConvertible, Hashable, Sendable {
    var appName: String?
    var bundleIdentifier: String
    var processIdentifier: pid_t?

    var description: String {
        let app = appName.map { " app=\($0)" } ?? ""
        if let processIdentifier {
            return "bundle=\(bundleIdentifier)\(app) pid=\(processIdentifier)"
        }
        return "bundle=\(bundleIdentifier)\(app)"
    }
}

private struct TyperetAccessibilityCandidate {
    var name: String
    var element: AXUIElement
}

private struct TyperetFocusedAccessibilityMetadata {
    var candidate: TyperetAccessibilityCandidate
    var role: String?
    var subrole: String?
    var hasSelectedTextRange: Bool
}

struct TyperetAccessibilityMetadata: Sendable {
    var isSecure: Bool
    var appContext: TyperetAppContext
    var screenTerms: [String] = []
}
