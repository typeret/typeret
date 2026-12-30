import AppKit
import ApplicationServices
import Carbon
import Foundation
import TyperetInputMethodCore

struct TyperetScreenContextSnapshot: Sendable {
    var axBlockCount: Int
    var axNodesVisited: Int
    var terms: [String]
    var strategy: String
    var axElapsedMs: Double
    var extractElapsedMs: Double
    var truncatedByBudget: Bool
    var isSecure: Bool
}

/// Layer 1 macOS digital screen-context provider:
/// 1. Cursor-up AX active-pane walk (bounded root + walk budgets enforced per IPC call,
///    sidebar/chrome/landmark/secure/password-manager exclusion, table/grid top-first
///    vs chat bottom-first ordering).
/// 2. Feeds `[TyperetScreenTextBlock]` into Layer 2 `TyperetScreenTermsExtractor`.
///
/// MUST run strictly on a background utility queue (never on the synchronous Enter hot path).
final class TyperetScreenContextProvider: @unchecked Sendable {
    private static let defaultRootBudgetMs: Double = 80.0
    private static let defaultWalkBudgetMs: Double = 80.0
    private static let defaultMaxNodes = 900
    private static let defaultMaxDepth = 26
    private static let defaultMaxTotalChars = 30_000
    private static let maxSingleAXTimeoutSec: Double = 0.08
    private static let minSingleAXTimeoutSec: Double = 0.02

    private static let skipRoles: Set<String> = [
        "AXToolbar", "AXTabGroup", "AXMenuBar", "AXMenu", "AXMenuItem",
        "AXScrollBar", "AXRuler", "AXMatte", "AXSheet", "AXDrawer",
        "AXOutline",
    ]

    private static let textRoles: Set<String> = [
        "AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXLink", "AXCell",
    ]

    private static let topFirstRoles: Set<String> = [
        "AXTable", "AXGrid", "AXList",
    ]

    private static let skipLandmarkSubroles: Set<String> = [
        "AXLandmarkNavigation",
        "AXLandmarkComplementary",
        "AXLandmarkBanner",
        "AXLandmarkContentInfo",
    ]

    private static let sensitiveBundlePrefixes: [String] = [
        "com.1password.",
        "com.agilebits.",
        "com.bitwarden.",
        "org.keepassxc.",
        "com.dashlane.",
        "com.lastpass.",
    ]

    private static let sensitiveBundleIDs: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]

    private let ownerTokens: [String]

    init() {
        var tokens: [String] = []
        let user = NSUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        if user.count >= 3 {
            tokens.append(user)
        }
        let fullName = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        if fullName.count >= 3 {
            tokens.append(fullName)
            for part in fullName.split(whereSeparator: \.isWhitespace) where part.count >= 3 {
                tokens.append(String(part))
            }
        }
        self.ownerTokens = tokens
    }

    static func isSensitiveApp(bundleIdentifier: String) -> Bool {
        if sensitiveBundleIDs.contains(bundleIdentifier) {
            return true
        }
        return sensitiveBundlePrefixes.contains { bundleIdentifier.hasPrefix($0) }
    }

    func collectSnapshot(
        source: TyperetEditingContextClientSource,
        windowTitle: String?
    ) -> TyperetScreenContextSnapshot {
        // Fail closed BEFORE touching AX for Secure Input or password managers.
        if IsSecureEventInputEnabled() || Self.isSensitiveApp(bundleIdentifier: source.bundleIdentifier) {
            return TyperetScreenContextSnapshot(
                axBlockCount: 0,
                axNodesVisited: 0,
                terms: [],
                strategy: "skipped_sensitive",
                axElapsedMs: 0,
                extractElapsedMs: 0,
                truncatedByBudget: false,
                isSecure: true
            )
        }

        let axResult = collectAXActivePaneBlocks(source: source)
        if axResult.isSecure {
            return TyperetScreenContextSnapshot(
                axBlockCount: 0,
                axNodesVisited: axResult.nodesVisited,
                terms: [],
                strategy: "ax_secure",
                axElapsedMs: axResult.elapsedMs,
                extractElapsedMs: 0,
                truncatedByBudget: false,
                isSecure: true
            )
        }

        let extractStart = DispatchTime.now().uptimeNanoseconds
        let terms = TyperetScreenTermsExtractor.extract(
            blocks: axResult.blocks,
            windowTitle: axResult.windowTitle ?? windowTitle,
            ownerTokens: ownerTokens
        )
        let extractMs = Double(DispatchTime.now().uptimeNanoseconds - extractStart) / 1_000_000.0

        return TyperetScreenContextSnapshot(
            axBlockCount: axResult.blocks.count,
            axNodesVisited: axResult.nodesVisited,
            terms: terms,
            strategy: axResult.strategy,
            axElapsedMs: axResult.elapsedMs,
            extractElapsedMs: extractMs,
            truncatedByBudget: axResult.truncatedByBudget,
            isSecure: false
        )
    }

    // MARK: - Private AX Active-Pane Traversal

    private struct AXBudget {
        let startNs: UInt64
        let deadlineNs: UInt64
        var exceeded: Bool = false

        init(budgetMs: Double) {
            let now = DispatchTime.now().uptimeNanoseconds
            self.startNs = now
            self.deadlineNs = now &+ UInt64(max(1.0, budgetMs) * 1_000_000.0)
        }

        func elapsedMs() -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        }

        mutating func remainingTimeoutSeconds() -> Float? {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadlineNs else {
                exceeded = true
                return nil
            }
            let remainingSec = Double(deadlineNs - now) / 1_000_000_000.0
            guard remainingSec > 0.002 else {
                exceeded = true
                return nil
            }
            return Float(min(
                TyperetScreenContextProvider.maxSingleAXTimeoutSec,
                max(TyperetScreenContextProvider.minSingleAXTimeoutSec, remainingSec)
            ))
        }
    }

    private struct AXPaneCollection {
        var blocks: [TyperetScreenTextBlock]
        var nodesVisited: Int
        var windowTitle: String?
        var strategy: String
        var elapsedMs: Double
        var truncatedByBudget: Bool
        var isSecure: Bool
    }

    private func collectAXActivePaneBlocks(
        source: TyperetEditingContextClientSource
    ) -> AXPaneCollection {
        let rootBudgetMs = Self.defaultRootBudgetMs
        let walkBudgetMs = Self.defaultWalkBudgetMs
        let maxNodes = Self.defaultMaxNodes
        let maxDepth = Self.defaultMaxDepth
        let maxTotalChars = Self.defaultMaxTotalChars
        guard AXIsProcessTrusted(), let pid = source.processIdentifier else {
            return AXPaneCollection(
                blocks: [],
                nodesVisited: 0,
                windowTitle: nil,
                strategy: "unavailable",
                elapsedMs: 0,
                truncatedByBudget: false,
                isSecure: false
            )
        }

        let totalStartNs = DispatchTime.now().uptimeNanoseconds
        func totalElapsedMs() -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - totalStartNs) / 1_000_000.0
        }

        var rootBudget = AXBudget(budgetMs: rootBudgetMs)
        let axApp = AXUIElementCreateApplication(pid)

        var targetWin: AXUIElement?
        if let focused = copyAttr(axApp, kAXFocusedWindowAttribute as String, budget: &rootBudget),
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            targetWin = (focused as! AXUIElement)
        } else if !rootBudget.exceeded,
                  let wins = copyAttr(axApp, kAXWindowsAttribute as String, budget: &rootBudget) as? [AXUIElement] {
            targetWin = wins.first
        }

        guard let win = targetWin else {
            return AXPaneCollection(
                blocks: [],
                nodesVisited: 0,
                windowTitle: nil,
                strategy: rootBudget.exceeded ? "budget_exceeded" : "no_window",
                elapsedMs: totalElapsedMs(),
                truncatedByBudget: rootBudget.exceeded,
                isSecure: false
            )
        }

        let winTitle = copyString(win, kAXTitleAttribute as String, budget: &rootBudget)
        let winFrame = copyFrame(win, budget: &rootBudget)

        let rootResult = findActiveRoot(
            pid: pid,
            axApp: axApp,
            win: win,
            winFrame: winFrame,
            budget: &rootBudget,
            budgetMs: rootBudgetMs
        )
        if rootResult.isSecure {
            return AXPaneCollection(
                blocks: [],
                nodesVisited: 0,
                windowTitle: winTitle,
                strategy: "focused_secure",
                elapsedMs: totalElapsedMs(),
                truncatedByBudget: false,
                isSecure: true
            )
        }

        // Dedicated walk budget so root discovery on deep Electron DOMs never starves text collection to 0 blocks.
        var walkBudget = AXBudget(budgetMs: walkBudgetMs)
        let root = rootResult.element

        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        var truncated = false
        var seen = Set<String>()
        var blocks: [TyperetScreenTextBlock] = []
        var totalChars = 0

        while !walkBudget.exceeded, let (el, depth) = stack.popLast() {
            if visited >= maxNodes || totalChars >= maxTotalChars || walkBudget.elapsedMs() >= walkBudgetMs {
                truncated = true
                break
            }
            visited += 1
            let role = copyString(el, kAXRoleAttribute as String, budget: &walkBudget) ?? "Unknown"
            if walkBudget.exceeded {
                truncated = true
                break
            }
            if Self.skipRoles.contains(role) || isSecureElement(el, role: role, budget: &walkBudget) {
                continue
            }
            // HTML landmarks only appear on container roles (not leaf AXStaticText/AXHeading),
            // so skip redundant AXSubrole IPC calls on leaf text nodes.
            if !Self.textRoles.contains(role),
               let sub = copyString(el, kAXSubroleAttribute as String, budget: &walkBudget),
               Self.skipLandmarkSubroles.contains(sub) {
                continue
            }

            if Self.textRoles.contains(role) {
                let attrs = role == "AXHeading"
                    ? [kAXTitleAttribute as String, kAXValueAttribute as String]
                    : [kAXValueAttribute as String, kAXTitleAttribute as String]
                for attr in attrs {
                    if let txt = copyString(el, attr, budget: &walkBudget) {
                        // Bound huge AXTextArea values from the tail in O(bounded) BEFORE
                        // newline splitting so multi-MB terminal scrollback cannot exceed budget.
                        let bounded: Substring
                        let didTruncateTail: Bool
                        if txt.utf8.count > 48_000,
                           let tailStart = txt.index(txt.endIndex, offsetBy: -24_000, limitedBy: txt.startIndex) {
                            bounded = txt[tailStart...]
                            didTruncateTail = true
                        } else {
                            bounded = txt[...]
                            didTruncateTail = false
                        }
                        var lines = bounded.split(whereSeparator: \.isNewline)
                        var skipNextLineForSecretLabel = false
                        if didTruncateTail {
                            if lines.count > 2 {
                                lines.removeFirst(2)
                            } else {
                                lines.removeAll()
                            }
                        }
                        if lines.count > 120 {
                            let precedingLine = lines[lines.count - 121].trimmingCharacters(in: .whitespacesAndNewlines)
                            skipNextLineForSecretLabel = TyperetScreenTermsExtractor.isStandaloneSecretLabelLine(precedingLine)
                            lines = Array(lines.suffix(120))
                        }
                        for sub in lines {
                            if walkBudget.elapsedMs() >= walkBudgetMs {
                                truncated = true
                                walkBudget.exceeded = true
                                break
                            }
                            let s = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                            if skipNextLineForSecretLabel {
                                skipNextLineForSecretLabel = false
                                continue
                            }
                            if TyperetScreenTermsExtractor.isStandaloneSecretLabelLine(s) {
                                skipNextLineForSecretLabel = true
                                continue
                            }
                            if s.count >= 2 && s.count <= 400 && seen.insert(s).inserted {
                                blocks.append(TyperetScreenTextBlock(text: s, confidenceTier: .high))
                                totalChars += s.count
                                if totalChars >= maxTotalChars {
                                    break
                                }
                            }
                        }
                    }
                    if totalChars >= maxTotalChars || walkBudget.exceeded {
                        break
                    }
                }
            }

            if depth < maxDepth && totalChars < maxTotalChars && !walkBudget.exceeded {
                let children = copyChildren(el, budget: &walkBudget)
                if !children.isEmpty {
                    if Self.topFirstRoles.contains(role) {
                        let slice = children.count > 120 ? Array(children.prefix(120)) : children
                        for ch in slice.reversed() {
                            stack.append((ch, depth + 1))
                        }
                    } else if children.count > 120 {
                        for ch in children.prefix(40).reversed() {
                            stack.append((ch, depth + 1))
                        }
                        for ch in children.suffix(80) {
                            stack.append((ch, depth + 1))
                        }
                    } else {
                        for ch in children {
                            stack.append((ch, depth + 1))
                        }
                    }
                }
            }
        }

        return AXPaneCollection(
            blocks: blocks,
            nodesVisited: visited,
            windowTitle: winTitle,
            strategy: rootResult.strategy,
            elapsedMs: totalElapsedMs(),
            truncatedByBudget: truncated || walkBudget.exceeded,
            isSecure: false
        )
    }

    private func resolveFocusedElement(
        pid: pid_t,
        axApp: AXUIElement,
        budget: inout AXBudget
    ) -> AXUIElement? {
        // Prefer systemWide focused element (verified by PID) because Electron apps
        // frequently expose AXTextArea on systemWide while failing/stalling on axApp.
        let systemWide = AXUIElementCreateSystemWide()
        if let sysVal = copyAttr(systemWide, kAXFocusedUIElementAttribute as String, budget: &budget),
           CFGetTypeID(sysVal) == AXUIElementGetTypeID() {
            let focused = sysVal as! AXUIElement
            var focusedPID: pid_t = 0
            if AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == pid {
                return focused
            }
        }
        if !budget.exceeded,
           let appVal = copyAttr(axApp, kAXFocusedUIElementAttribute as String, budget: &budget),
           CFGetTypeID(appVal) == AXUIElementGetTypeID() {
            return (appVal as! AXUIElement)
        }
        return nil
    }

    private func findActiveRoot(
        pid: pid_t,
        axApp: AXUIElement,
        win: AXUIElement,
        winFrame: CGRect?,
        budget: inout AXBudget,
        budgetMs: Double
    ) -> (element: AXUIElement, strategy: String, isSecure: Bool) {
        // Strategy 1: Bottom-up from focused element (up to 32 hops for deep Electron DOMs)
        if let focused = resolveFocusedElement(pid: pid, axApp: axApp, budget: &budget) {
            let focusedRole = copyString(focused, kAXRoleAttribute as String, budget: &budget) ?? ""
            if isSecureElement(focused, role: focusedRole, budget: &budget) {
                return (win, "focused_secure", true)
            }

            var cur: AXUIElement = focused
            var bestScrollArea: AXUIElement?
            var bestTextArea: AXUIElement?
            for _ in 0..<32 {
                if budget.exceeded || budget.elapsedMs() >= budgetMs * 0.7 {
                    break
                }
                let r = copyString(cur, kAXRoleAttribute as String, budget: &budget) ?? ""
                if r == "AXWebArea" {
                    return (cur, "focused_up->AXWebArea", false)
                }
                if r == "AXScrollArea" {
                    bestScrollArea = cur
                } else if r == "AXTextArea" && bestTextArea == nil {
                    bestTextArea = cur
                }
                if r == "AXWindow" {
                    break
                }
                guard let parentVal = copyAttr(cur, kAXParentAttribute as String, budget: &budget),
                      CFGetTypeID(parentVal) == AXUIElementGetTypeID()
                else {
                    break
                }
                let parent = parentVal as! AXUIElement
                let pr = copyString(parent, kAXRoleAttribute as String, budget: &budget) ?? ""
                if pr == "AXSplitGroup" {
                    return (cur, "focused_up->SplitPane(\(r))", false)
                }
                cur = parent
            }
            if let scroll = bestScrollArea {
                return (scroll, "focused_up->AXScrollArea", false)
            }
            if let textArea = bestTextArea {
                if let val = copyString(textArea, kAXValueAttribute as String, budget: &budget), val.prefix(40).count >= 40 {
                    return (textArea, "focused_up->AXTextArea", false)
                }
            }
        }

        // Strategy 2: Shallow BFS from window (skipping chrome/sidebars)
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var idx = 0
        var widestPane: (AXUIElement, Double, String)?
        var fallbackTextArea: AXUIElement?
        let winW = Double(winFrame?.width ?? 0)

        while idx < queue.count && idx < 180 {
            if budget.exceeded || budget.elapsedMs() >= budgetMs * 0.6 {
                break
            }
            let (el, depth) = queue[idx]
            idx += 1
            let r = copyString(el, kAXRoleAttribute as String, budget: &budget) ?? ""
            if Self.skipRoles.contains(r) {
                continue
            }
            if r == "AXWebArea" {
                return (el, "bfs->AXWebArea", false)
            }
            if r == "AXTextArea" && fallbackTextArea == nil {
                fallbackTextArea = el
            }
            if r == "AXSplitGroup" {
                let kids = copyChildren(el, budget: &budget)
                var bestChild: (AXUIElement, Double, String)?
                for kid in kids {
                    if budget.exceeded { break }
                    let kr = copyString(kid, kAXRoleAttribute as String, budget: &budget) ?? ""
                    if Self.skipRoles.contains(kr) || kr == "AXSplitter" { continue }
                    let w = Double(copyFrame(kid, budget: &budget)?.width ?? 0)
                    if bestChild == nil || w > bestChild!.1 {
                        bestChild = (kid, w, kr)
                    }
                }
                if let bc = bestChild, (winW == 0 || bc.1 >= winW * 0.45) {
                    widestPane = bc
                    queue.append((bc.0, depth + 1))
                    continue
                }
            }
            if depth < 8 && !budget.exceeded {
                for ch in copyChildren(el, budget: &budget).prefix(40) {
                    queue.append((ch, depth + 1))
                }
            }
        }

        if let wp = widestPane {
            return (wp.0, "bfs->MainSplitPane(\(wp.2))", false)
        }
        if let ta = fallbackTextArea {
            return (ta, "bfs->AXTextArea", false)
        }
        return (win, "fallback->AXWindow", false)
    }

    private func copyAttr(_ el: AXUIElement, _ attr: String, budget: inout AXBudget) -> CFTypeRef? {
        guard let timeout = budget.remainingTimeoutSeconds() else {
            return nil
        }
        AXUIElementSetMessagingTimeout(el, timeout)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, attr as CFString, &value)
        if err != .success {
            _ = budget.remainingTimeoutSeconds()
            return nil
        }
        return value
    }

    private func copyString(_ el: AXUIElement, _ attr: String, budget: inout AXBudget) -> String? {
        guard let v = copyAttr(el, attr, budget: &budget), let s = v as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func copyChildren(_ el: AXUIElement, budget: inout AXBudget) -> [AXUIElement] {
        (copyAttr(el, kAXChildrenAttribute as String, budget: &budget) as? [AXUIElement]) ?? []
    }

    private func copyFrame(_ el: AXUIElement, budget: inout AXBudget) -> CGRect? {
        guard let posVal = copyAttr(el, kAXPositionAttribute as String, budget: &budget),
              let sizeVal = copyAttr(el, kAXSizeAttribute as String, budget: &budget),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        else {
            return nil
        }
        return CGRect(origin: pos, size: size)
    }

    private func isSecureElement(_ el: AXUIElement, role: String, budget: inout AXBudget) -> Bool {
        if role == "AXSecureTextField" { return true }
        // Only text input fields can have a secure text subrole; skip subrole IPC on static labels/containers.
        guard role == "AXTextField" || role == "AXTextArea" else {
            return false
        }
        if let sub = copyString(el, kAXSubroleAttribute as String, budget: &budget),
           sub.localizedCaseInsensitiveContains("secure") {
            return true
        }
        return false
    }
}
