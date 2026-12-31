import AppKit
import Carbon
import InputMethodKit
import TyperetInputMethodCore

private struct TyperetSlowConversionContextRead {
    var context: TyperetEditingContext?
    var source: TyperetEditingContextClientSource?
    var result: String

    var logData: [String: Any] {
        [
            "result": result,
            "no_ax_sync": true
        ]
    }
}

/// InputMethodKit creates one controller per client session, but the standard
/// IMKCandidates panel should be shared per IMKServer.  The registry keeps one
/// strong panel per server and only a weak reference to the controller that
/// currently owns/displayed it, so another client's deactivate cannot hide a
/// different client's active candidate panel.
@MainActor
private final class TyperetCandidatePanelRegistry {
    static let shared = TyperetCandidatePanelRegistry()

    private final class Entry {
        let panel: IMKCandidates
        weak var owner: TyperetInputController?

        init(panel: IMKCandidates, owner: TyperetInputController) {
            self.panel = panel
            self.owner = owner
        }
    }

    private struct PendingClick {
        let token: UInt64
        let windowNumber: Int
        let downScreenPoint: NSPoint
        let serverKey: ObjectIdentifier
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var localMouseMonitor: Any?
    private var pendingClick: PendingClick?
    private var nextClickToken: UInt64 = 0

    private init() {}

    func panel(for server: IMKServer, owner: TyperetInputController) -> IMKCandidates? {
        let key = ObjectIdentifier(server)
        if let entry = entries[key] {
            entry.owner = owner
            return entry.panel
        }
        guard let panel = IMKCandidates(
            server: server,
            panelType: kIMKSingleColumnScrollingCandidatePanel,
            styleType: kIMKMain
        ) else {
            return nil
        }
        panel.setDismissesAutomatically(false)
        panel.setAttributes([IMKCandidatesSendServerKeyEventFirst: true])
        entries[key] = Entry(panel: panel, owner: owner)
        return panel
    }

    func installClickMonitorIfNeeded() {
        guard localMouseMonitor == nil else {
            return
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            self?.handleLocalMouseEvent(event)
            return event
        }
    }

    func ownedPanel(for server: IMKServer, owner: TyperetInputController) -> IMKCandidates? {
        guard let entry = entries[ObjectIdentifier(server)], entry.owner === owner else {
            return nil
        }
        return entry.panel
    }

    func hideIfOwned(for server: IMKServer?, owner: TyperetInputController) {
        guard let server,
              let entry = entries[ObjectIdentifier(server)],
              entry.owner === owner
        else {
            return
        }
        entry.panel.hide()
        clearPendingClickIfMatching(serverKey: ObjectIdentifier(server))
        removeClickMonitorIfIdle()
    }

    func releaseOwnership(for server: IMKServer?, owner: TyperetInputController) {
        guard let server,
              let entry = entries[ObjectIdentifier(server)],
              entry.owner === owner
        else {
            return
        }
        entry.panel.hide()
        entry.owner = nil
        clearPendingClickIfMatching(serverKey: ObjectIdentifier(server))
        removeClickMonitorIfIdle()
    }

    private func handleLocalMouseEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            handleLocalMouseDown(event)
        case .leftMouseUp:
            handleLocalMouseUp(event)
        default:
            break
        }
    }

    private func handleLocalMouseDown(_ event: NSEvent) {
        pendingClick = nil
        guard let window = event.window,
              !window.styleMask.contains(.titled)
        else {
            return
        }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        guard let (serverKey, _) = visibleEntry(containing: screenPoint),
              !isInteractiveChromeView(window.contentView?.hitTest(event.locationInWindow))
        else {
            return
        }
        nextClickToken &+= 1
        let token = nextClickToken
        pendingClick = PendingClick(
            token: token,
            windowNumber: window.windowNumber,
            downScreenPoint: screenPoint,
            serverKey: serverKey
        )
        Task { @MainActor [weak self] in
            self?.commitPendingClickIfMouseReleased(token: token)
        }
    }

    private func handleLocalMouseUp(_ event: NSEvent) {
        guard let pending = pendingClick else {
            return
        }
        pendingClick = nil
        guard let window = event.window,
              window.windowNumber == pending.windowNumber,
              !isInteractiveChromeView(window.contentView?.hitTest(event.locationInWindow))
        else {
            return
        }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        guard isClickReleaseValid(downPoint: pending.downScreenPoint, upPoint: screenPoint, serverKey: pending.serverKey) else {
            return
        }
        let serverKey = pending.serverKey
        Task { @MainActor [weak self] in
            self?.commitVisibleCandidate(for: serverKey)
        }
    }

    private func commitPendingClickIfMouseReleased(token: UInt64) {
        guard let pending = pendingClick, pending.token == token else {
            return
        }
        // If left button is still held down, wait for the matching leftMouseUp event.
        guard (NSEvent.pressedMouseButtons & 1) == 0 else {
            return
        }
        pendingClick = nil
        let releasePoint = NSEvent.mouseLocation
        guard isClickReleaseValid(
            downPoint: pending.downScreenPoint,
            upPoint: releasePoint,
            serverKey: pending.serverKey
        ) else {
            return
        }
        commitVisibleCandidate(for: pending.serverKey)
    }

    private func commitVisibleCandidate(for serverKey: ObjectIdentifier) {
        guard let entry = entries[serverKey],
              let owner = entry.owner,
              entry.panel.isVisible()
        else {
            return
        }
        let selectedText = entry.panel.selectedCandidateString()?.string
        owner.commitCandidateFromPanelClick(selectedText: selectedText)
    }

    private func visibleEntry(containing screenPoint: NSPoint) -> (ObjectIdentifier, Entry)? {
        for (key, entry) in entries {
            guard entry.owner != nil, entry.panel.isVisible() else {
                continue
            }
            let frame = entry.panel.candidateFrame()
            guard frame.width > 0, frame.height > 0, frame.contains(screenPoint) else {
                continue
            }
            return (key, entry)
        }
        return nil
    }

    private func isClickReleaseValid(
        downPoint: NSPoint,
        upPoint: NSPoint,
        serverKey: ObjectIdentifier
    ) -> Bool {
        guard let entry = entries[serverKey],
              entry.owner != nil,
              entry.panel.isVisible()
        else {
            return false
        }
        let frame = entry.panel.candidateFrame()
        guard frame.width > 0, frame.height > 0, frame.contains(upPoint) else {
            return false
        }
        let distance = hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y)
        return distance <= 12.0
    }

    private func isInteractiveChromeView(_ view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is NSScroller || candidate is NSStepper || candidate is NSButton {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    private func clearPendingClickIfMatching(serverKey: ObjectIdentifier) {
        if pendingClick?.serverKey == serverKey {
            pendingClick = nil
        }
    }

    private func removeClickMonitorIfIdle() {
        guard !entries.values.contains(where: { $0.panel.isVisible() }) else {
            return
        }
        pendingClick = nil
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }
}

@objc(TyperetInputController)
@MainActor
final class TyperetInputController: IMKInputController {
    private let session = TyperetInputSession()
    private var postCommitCorrectionTracker = TyperetPostCommitCorrectionTracker()
    private var boundarySplitterTrigger = TyperetBoundarySplitterTrigger.fromModelMeta(
        in: TyperetBoundarySplitterClient.shared.modelDirectoryURL
    )
    private var activeBoundarySplitTask: Task<Void, Never>?
    private var boundarySplitToken: UInt64 = 0
    private var slowClient: TyperetFTClient?
    private let userDictionaryStore = TyperetUserDictionaryStore.shared
    private let editingContextReader = TyperetEditingContextReader()
    private lazy var contextCollector = TyperetContextCollector(reader: editingContextReader)
    private var activeCompositionID: String?
    private var editingContextReplacementSnapshot: TyperetEditingContextReplacementSnapshot?
    private var directCommandForwardingState: TyperetDirectCommandForwardingState?
    private var prewarmCoordinator = TyperetPrewarmCoordinator()
    private var activePrewarmTask: Task<Void, Never>?
    private var activePrewarmToken: UUID?
    private var prewarmContextCompositionID: String?
    private var prewarmEditingContext: TyperetEditingContext?
    private var prewarmContextSource: TyperetEditingContextClientSource?
    private var compositionBaseEditingContext: TyperetEditingContext?
    private var compositionContextIsSecure = false
    private var compositionCommittedPrefix = ""
    private var isAutoChunkSuspendedForComposition = false
    private var hasCompositionMarkedText = false
    private var isServerActive = false
    private var isSyncingCandidatePanel = false
    private var bracketPickerSession: TyperetBracketPickerSession?

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        self.slowClient = loadSlowClient()
        applyContextCollectionSetting()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleConfigurationDidChange(_:)),
            name: TyperetFTConfiguration.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUserDictionaryDidChange(_:)),
            name: TyperetUserDictionaryStore.didChangeNotification,
            object: nil
        )
        TyperetLogger.shared.info(event: "controller.initialized", component: "controller")
    }

    deinit {
        // The registry tracks owners weakly; normal teardown hides and releases
        // the shared panel in inputControllerWillClose / deactivateServer.
        NotificationCenter.default.removeObserver(self)
    }

    override func inputControllerWillClose() {
        dismissConversionErrorHUD()
        cancelBracketPicker(client: client())
        let activeServer = server()
        TyperetCandidatePanelRegistry.shared.releaseOwnership(for: activeServer, owner: self)
        super.inputControllerWillClose()
    }

    @objc private func handleConfigurationDidChange(_ notification: Notification) {
        reloadSlowClient()
    }

    @objc private func handleUserDictionaryDidChange(_ notification: Notification) {
        cancelActivePrewarm(resetState: true)
    }

    override func activateServer(_ sender: Any!) {
        dismissConversionErrorHUD()
        dismissBracketPicker()
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "input_activated", client: sender)
        super.activateServer(sender)
        isServerActive = true
        syncConfigurationFromDiskIfNeeded()
        contextCollector.activate(client: sender)
        TyperetLogger.shared.info(
            event: "input.activated",
            component: "input",
            client: source(from: sender)
        )
    }

    override func deactivateServer(_ sender: Any!) {
        dismissConversionErrorHUD()
        cancelBracketPicker(client: sender)
        postCommitCorrectionTracker.reset()
        isServerActive = false
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        hideCandidatePanel()
        endDirectCommandForwarding(reason: "input_deactivated", client: sender)
        let committedComposition = commitCurrentComposition(
            client: sender,
            reason: "input_deactivated"
        )
        if !committedComposition {
            clearComposition(client: sender, notifyClient: false)
        }
        contextCollector.deactivate()
        super.deactivateServer(sender)
        TyperetLogger.shared.info(
            event: "input.deactivated",
            component: "input",
            client: source(from: sender)
        )
    }

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        dismissConversionErrorHUD()
        cancelBracketPicker(client: sender)
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "input_mode_changed", client: sender)
        hideCandidatePanel()
        let cancelledCandidateSelection = session.cancelCandidateSelection()
        let cancelledDirectConversion = session.cancelDirectConversion()
        guard let mode = value as? String ?? (value as? NSString).map(String.init) else {
            super.setValue(value, forTag: tag, client: sender)
            if cancelledCandidateSelection || cancelledDirectConversion {
                restoreCompositionAfterInputModeChange(client: sender)
            }
            return
        }
        // Roman is present only as an IMK compatibility submode. typeret exposes
        // Japanese as the only user-facing behavior, so do not pass through raw
        // ASCII when macOS reports the compatibility Roman mode.
        TyperetLogger.shared.info(
            event: "input.mode_changed",
            component: "input",
            client: source(from: sender),
            data: ["mode": mode]
        )
        super.setValue(value, forTag: tag, client: sender)
        restoreCompositionAfterInputModeChange(client: sender)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown else {
            return false
        }
        return handleInput(
            characters: event.characters ?? "",
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            client: sender
        )
    }

    override func inputText(_ string: String!, key keyCode: Int, modifiers flags: Int, client sender: Any!) -> Bool {
        return handleInput(
            characters: string ?? "",
            keyCode: UInt16(keyCode),
            modifiers: NSEvent.ModifierFlags(rawValue: UInt(flags)),
            client: sender
        )
    }

    override func inputText(_ string: String!, client sender: Any!) -> Bool {
        return handleInput(
            characters: string ?? "",
            keyCode: 0,
            modifiers: [],
            client: sender
        )
    }

    override func didCommand(by selector: Selector!, client sender: Any!) -> Bool {
        if !isServerActive, sender is IMKTextInput {
            isServerActive = true
        }
        endDirectCommandForwarding(reason: "command_selector", client: sender)
        guard let selector else {
            return false
        }
        if bracketPickerSession != nil {
            return handleBracketPickerCommand(selector: selector, client: sender)
        }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertParagraphSeparator(_:)):
            return handleEnter(client: sender)
        case #selector(NSResponder.deleteBackward(_:)):
            return handleBackspace(client: sender)
        case #selector(NSResponder.deleteForward(_:)):
            return handleDeleteForward(client: sender)
        case #selector(NSResponder.deleteToEndOfLine(_:)),
             #selector(NSResponder.deleteToEndOfParagraph(_:)):
            return handleDeleteToEndOfLine(client: sender)
        case #selector(NSResponder.deleteToBeginningOfLine(_:)),
             #selector(NSResponder.deleteToBeginningOfParagraph(_:)):
            return handleDeleteToBeginningOfLine(client: sender)
        case #selector(NSResponder.cancelOperation(_:)):
            return handleEscape(client: sender)
        case #selector(NSResponder.moveLeft(_:)),
             #selector(NSResponder.moveBackward(_:)):
            return handleCursorMove(left: true, client: sender)
        case #selector(NSResponder.moveRight(_:)),
             #selector(NSResponder.moveForward(_:)):
            return handleCursorMove(left: false, client: sender)
        case #selector(NSResponder.moveToBeginningOfLine(_:)),
             #selector(NSResponder.moveToBeginningOfParagraph(_:)):
            return handleCursorMoveToBoundary(start: true, client: sender)
        case #selector(NSResponder.moveToEndOfLine(_:)),
             #selector(NSResponder.moveToEndOfParagraph(_:)):
            return handleCursorMoveToBoundary(start: false, client: sender)
        case #selector(NSResponder.insertTab(_:)):
            return handleTab(client: sender)
        case #selector(NSResponder.insertBacktab(_:)):
            return handlePreviousCandidate(client: sender)
        case #selector(NSResponder.moveUp(_:)):
            return session.isSelectingCandidate ? handlePreviousCandidate(client: sender) : false
        case #selector(NSResponder.moveDown(_:)):
            return session.isSelectingCandidate ? handleNextCandidate(client: sender) : false
        default:
            return false
        }
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    override func candidates(_ sender: Any!) -> [Any]! {
        if let pickerSession = bracketPickerSession {
            return pickerSession.candidateList
        }
        guard session.isSelectingCandidate else {
            return []
        }
        return session.candidateList
    }

    override func candidateSelectionChanged(_ candidateString: NSAttributedString!) {
        guard !isSyncingCandidatePanel else {
            return
        }
        let text = candidateString?.string ?? ""
        if var pickerSession = bracketPickerSession {
            guard !text.isEmpty, pickerSession.selectCandidate(matching: text) else {
                return
            }
            bracketPickerSession = pickerSession
            updateBracketMarkedText(pickerSession.selectedMarkedText, client: client())
            return
        }
        guard session.isSelectingCandidate else {
            return
        }
        guard !text.isEmpty, session.selectCandidate(matching: text) else {
            return
        }
        updateMarkedText(client: client())
    }

    override func candidateSelected(_ candidateString: NSAttributedString!) {
        commitCandidateFromPanelClick(selectedText: candidateString?.string)
    }

    func commitCandidateFromPanelClick(selectedText: String?) {
        let text = selectedText ?? ""
        if var pickerSession = bracketPickerSession {
            if !text.isEmpty {
                _ = pickerSession.selectCandidate(matching: text)
                bracketPickerSession = pickerSession
            }
            commitBracketPickerSelection(pair: pickerSession.selectedPair, client: client())
            return
        }
        guard session.isSelectingCandidate else {
            return
        }
        if !text.isEmpty {
            _ = session.selectCandidate(matching: text)
        }
        _ = commitSelectedCandidate(client: client(), reason: "candidate_mouse_selected")
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "typeret")
        let settingsItem = NSMenuItem(
            title: "設定",
            action: #selector(openSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let dictionaryItem = NSMenuItem(
            title: "ユーザー辞書…",
            action: #selector(openUserDictionary(_:)),
            keyEquivalent: ""
        )
        dictionaryItem.target = self
        menu.addItem(dictionaryItem)

        menu.addItem(.separator())

        let updateItem: NSMenuItem
        if let available = TyperetUpdateController.shared.availableManifest {
            updateItem = NSMenuItem(
                title: "アップデートが利用可能 (v\(available.version))…",
                action: #selector(openAvailableUpdate(_:)),
                keyEquivalent: ""
            )
        } else {
            updateItem = NSMenuItem(
                title: "アップデートを確認…",
                action: #selector(checkForUpdatesFromMenu(_:)),
                keyEquivalent: ""
            )
        }
        updateItem.target = self
        menu.addItem(updateItem)

        let onboardingItem = NSMenuItem(
            title: "セットアップガイド…",
            action: #selector(openOnboarding(_:)),
            keyEquivalent: ""
        )
        onboardingItem.target = self
        menu.addItem(onboardingItem)
        return menu
    }

    @objc private func openSettings(_ sender: Any?) {
        TyperetSettingsWindowController.shared.showWindow(sender, selecting: .general)
    }

    @objc private func openUserDictionary(_ sender: Any?) {
        TyperetSettingsWindowController.shared.showWindow(sender, selecting: .userDictionary)
    }

    @objc private func checkForUpdatesFromMenu(_ sender: Any?) {
        TyperetSettingsWindowController.shared.showWindow(sender, selecting: .general)
        TyperetUpdateController.shared.checkForUpdates(manual: true)
    }

    @objc private func openAvailableUpdate(_ sender: Any?) {
        TyperetSettingsWindowController.shared.showWindow(sender, selecting: .general)
    }

    private func notifyBannersTypingActive(_ active: Bool) {
        TyperetAutoDictionaryBannerController.shared.setTypingActive(active)
        TyperetUpdateBannerController.shared.setTypingActive(active)
    }

    @objc private func openOnboarding(_ sender: Any?) {
        let setupAppURL = TyperetSetupIPC.setupAppURL(insideIMEBundle: Bundle.main.bundleURL)
        guard FileManager.default.fileExists(atPath: setupAppURL.path) else {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: setupAppURL, configuration: config)
    }

    private func handleInput(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        client sender: Any!
    ) -> Bool {
        if !isServerActive, sender is IMKTextInput {
            isServerActive = true
        }
        return handleInputDispatch(
            characters: characters,
            keyCode: keyCode,
            modifiers: modifiers,
            client: sender
        )
    }

    private func handleInputDispatch(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        client sender: Any!
    ) -> Bool {
        if isJISKanaKey(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            cancelBracketPicker(client: sender)
            endDirectCommandForwarding(reason: "input_mode_key", client: sender)
            restoreCompositionAfterInputModeChange(client: sender)
            return true
        }
        if bracketPickerSession != nil {
            if handleBracketPickerKeyInput(
                characters: characters,
                keyCode: keyCode,
                modifiers: modifiers,
                client: sender
            ) {
                return true
            }
        }
        if isBracketReplaceHotkey(
            keyCode: keyCode,
            modifiers: modifiers
        ) {
            return startBracketPicker(client: sender)
        }
        let isControlBackspace = modifiers.contains(.control)
            && keyCode == 4
            && (characters.isEmpty || characters == "\u{8}")
        if keyCode == 51 || isControlBackspace {
            return handleBackspace(client: sender)
        }
        if isDeleteForward(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleDeleteForward(client: sender)
        }
        if isDeleteToEndOfLine(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleDeleteToEndOfLine(client: sender)
        }
        if isDeleteToBeginningOfLine(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleDeleteToBeginningOfLine(client: sender)
        }
        if isControlCancel(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleControlCancel(client: sender)
        }
        let isTabKey = keyCode == 48 || characters == "\t"
        let isBacktabCharacter = characters == "\u{19}"
        if isTabKey || isBacktabCharacter {
            let disallowedTabModifiers = modifiers.intersection([.command, .control, .option])
            guard disallowedTabModifiers.isEmpty else {
                endDirectCommandForwarding(reason: "modified_tab", client: sender)
                return false
            }
            if isBacktabCharacter || modifiers.contains(.shift) {
                return handlePreviousCandidate(client: sender)
            }
            return handleTab(client: sender)
        }
        if let directMode = directConversionMode(
            characters: characters,
            keyCode: keyCode,
            modifiers: modifiers
        ) {
            return handleDirectConversion(directMode, client: sender)
        }
        let candidateNavigationModifiers = modifiers.intersection([.command, .control, .option, .shift])
        if session.isSelectingCandidate, candidateNavigationModifiers.isEmpty {
            if keyCode == 125 {
                return handleNextCandidate(client: sender)
            }
            if keyCode == 126 {
                return handlePreviousCandidate(client: sender)
            }
        }
        if isMoveLeft(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleCursorMove(left: true, client: sender)
        }
        if isMoveRight(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleCursorMove(left: false, client: sender)
        }
        if isMoveToStart(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleCursorMoveToBoundary(start: true, client: sender)
        }
        if isMoveToEnd(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            return handleCursorMoveToBoundary(start: false, client: sender)
        }
        if modifiers.intersection([.command, .control, .option]).isEmpty == false {
            endDirectCommandForwarding(reason: "modified_input", client: sender)
            return false
        }
        if isEnter(characters: characters, keyCode: keyCode) {
            return handleEnter(client: sender)
        }
        switch keyCode {
        case 53:
            return handleEscape(client: sender)
        default:
            guard isInsertableASCII(characters) else {
                endDirectCommandForwarding(reason: "non_ascii_input", client: sender)
                return false
            }
            if session.isSelectingCandidate {
                guard commitSelectedCandidate(client: sender, reason: "candidate_then_input") else {
                    return false
                }
                endDirectCommandForwarding(reason: "candidate_then_input", client: sender)
            } else if session.isDirectConverting {
                guard commitDirectConversion(client: sender, reason: "direct_conversion_then_input") else {
                    return false
                }
                endDirectCommandForwarding(reason: "direct_conversion_then_input", client: sender)
            }
            if session.snapshot.rawBuffer.isEmpty,
               characters.allSatisfy(\.isWhitespace) {
                endDirectCommandForwarding(reason: "whitespace", client: sender)
                if isShiftSpace(characters: characters, keyCode: keyCode, modifiers: modifiers) {
                    postCommitCorrectionTracker.reset()
                    commit("\u{3000}", client: sender)
                    return true
                }
                return false
            }
            if shouldForwardDirectCommandInput(characters: characters, client: sender) {
                return false
            }
            if session.snapshot.rawBuffer.isEmpty {
                activeCompositionID = UUID().uuidString
                compositionCommittedPrefix = ""
                isAutoChunkSuspendedForComposition = false
                boundarySplitterTrigger.reset()
                captureEditingContextReplacement(client: sender)
            }
            let previousRawBuffer = session.snapshot.rawBuffer
            dismissConversionErrorHUD()
            session.insert(characters)
            logRawBufferTrace(
                operation: "insert",
                beforeRaw: previousRawBuffer,
                afterRaw: session.snapshot.rawBuffer,
                insertedText: characters,
                client: sender
            )
            contextCollector.noteRawBufferTransition(
                client: sender,
                previousRawBuffer: previousRawBuffer,
                currentRawBuffer: session.snapshot.rawBuffer
            )
            if commitMarkdownDirectPrefixIfNeeded(client: sender) {
                return true
            }
            updateMarkedText(client: sender)
            tryTriggerBoundarySplitIfNeeded(client: sender)
            triggerPrewarmIfNeeded(client: sender)
            return true
        }
    }

    private func handleBackspace(client: Any!) -> Bool {
        dismissConversionErrorHUD()
        endDirectCommandForwarding(reason: "backspace", client: client)
        if session.snapshot.rawBuffer.isEmpty {
            postCommitCorrectionTracker.recordDelete(
                clientIdentity: source(from: client)?.clientIdentity
            )
            return false
        }
        let wasSelectingCandidate = session.isSelectingCandidate
        let previousRawBuffer = session.snapshot.rawBuffer
        cancelActiveBoundarySplit(resetTrigger: true)
        session.backspace()
        if wasSelectingCandidate {
            hideCandidatePanel()
        }
        logRawBufferTrace(
            operation: "backspace",
            beforeRaw: previousRawBuffer,
            afterRaw: session.snapshot.rawBuffer,
            insertedText: nil,
            client: client
        )
        contextCollector.noteRawBufferTransition(
            client: client,
            previousRawBuffer: previousRawBuffer,
            currentRawBuffer: session.snapshot.rawBuffer
        )
        if session.snapshot.rawBuffer.isEmpty {
            clearComposition(client: client)
        } else {
            updateMarkedText(client: client)
            triggerPrewarmIfNeeded(client: client)
        }
        return true
    }

    private func handleDeleteForward(client: Any!) -> Bool {
        handleCompositionDeletion(
            operation: "delete_forward",
            client: client,
            mutate: { session.deleteForward() }
        )
    }

    private func handleDeleteToEndOfLine(client: Any!) -> Bool {
        handleCompositionDeletion(
            operation: "delete_to_end",
            client: client,
            mutate: { session.deleteToEndOfLine() }
        )
    }

    private func handleDeleteToBeginningOfLine(client: Any!) -> Bool {
        handleCompositionDeletion(
            operation: "delete_to_beginning",
            client: client,
            mutate: { session.deleteToBeginningOfLine() }
        )
    }

    private func handleControlCancel(client: Any!) -> Bool {
        guard !session.snapshot.rawBuffer.isEmpty else {
            postCommitCorrectionTracker.reset()
            endDirectCommandForwarding(reason: "control_cancel", client: client)
            return false
        }
        return handleEscape(client: client)
    }

    private func handleCompositionDeletion(
        operation: String,
        client: Any!,
        mutate: () -> Void
    ) -> Bool {
        dismissConversionErrorHUD()
        endDirectCommandForwarding(reason: operation, client: client)
        if session.snapshot.rawBuffer.isEmpty {
            postCommitCorrectionTracker.reset()
            return false
        }
        let wasSelectingCandidate = session.isSelectingCandidate
        let wasDirectConverting = session.isDirectConverting
        let previousRawBuffer = session.snapshot.rawBuffer
        mutate()
        let didChange = session.snapshot.rawBuffer != previousRawBuffer
        if wasSelectingCandidate {
            hideCandidatePanel()
        }
        guard didChange || wasSelectingCandidate || wasDirectConverting else {
            return true
        }
        if didChange {
            cancelActiveBoundarySplit(resetTrigger: true)
            logRawBufferTrace(
                operation: operation,
                beforeRaw: previousRawBuffer,
                afterRaw: session.snapshot.rawBuffer,
                insertedText: nil,
                client: client
            )
            contextCollector.noteRawBufferTransition(
                client: client,
                previousRawBuffer: previousRawBuffer,
                currentRawBuffer: session.snapshot.rawBuffer
            )
        }
        if session.snapshot.rawBuffer.isEmpty {
            clearComposition(client: client)
        } else {
            updateMarkedText(client: client)
            if didChange {
                triggerPrewarmIfNeeded(client: client)
            }
        }
        return true
    }

    private func handleCursorMove(left: Bool, client: Any!) -> Bool {
        dismissConversionErrorHUD()
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "cursor_move", client: client)
        guard !session.snapshot.rawBuffer.isEmpty else {
            return false
        }
        let wasSelectingCandidate = session.isSelectingCandidate
        let wasDirectConverting = session.isDirectConverting
        cancelActiveBoundarySplit(resetTrigger: false)
        let didMove = left ? session.moveCursorLeft() : session.moveCursorRight()
        if wasSelectingCandidate {
            hideCandidatePanel()
        }
        guard didMove || wasSelectingCandidate || wasDirectConverting else {
            return true
        }
        updateMarkedText(client: client)
        return true
    }

    private func handleCursorMoveToBoundary(start: Bool, client: Any!) -> Bool {
        dismissConversionErrorHUD()
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "cursor_move", client: client)
        guard !session.snapshot.rawBuffer.isEmpty else {
            return false
        }
        let wasSelectingCandidate = session.isSelectingCandidate
        let wasDirectConverting = session.isDirectConverting
        cancelActiveBoundarySplit(resetTrigger: false)
        let didMove = start ? session.moveCursorToStart() : session.moveCursorToEnd()
        if wasSelectingCandidate {
            hideCandidatePanel()
        }
        guard didMove || wasSelectingCandidate || wasDirectConverting else {
            return true
        }
        updateMarkedText(client: client)
        return true
    }

    private func handleEnter(client: Any!) -> Bool {
        endDirectCommandForwarding(reason: "enter", client: client)
        if session.isSelectingCandidate {
            return commitSelectedCandidate(client: client, reason: "candidate_enter")
        }
        if session.isDirectConverting {
            return commitDirectConversion(client: client, reason: "direct_conversion_enter")
        }
        let snapshot = session.snapshot
        guard !snapshot.rawBuffer.isEmpty else {
            return false
        }
        _ = ensureCompositionID()
        logEnterPressed(snapshot: snapshot, client: client)
        guard slowClient != nil else {
            let caretRect = caretScreenRect(for: client)
            TyperetLogger.shared.error(
                event: "conversion.failed",
                component: "conversion",
                compositionID: activeCompositionID,
                client: source(from: client),
                data: [
                    "reason": "slow_client_unavailable",
                    "error_kind": TyperetConversionErrorKind.configurationUnavailable.rawValue,
                    "raw": TyperetLogger.shared.conversionTextPreview(snapshot.rawBuffer)
                ]
            )
            _ = commitCurrentComposition(client: client, reason: "conversion_unavailable")
            TyperetConversionErrorHUDController.shared.show(
                .configurationUnavailable(),
                caretRect: caretRect
            )
            return true
        }
        if session.activeSlowRequestForCurrentInput() != nil {
            TyperetLogger.shared.debug(
                event: "conversion.promoted_to_commit",
                component: "conversion",
                compositionID: activeCompositionID,
                client: source(from: client),
                data: ["raw": TyperetLogger.shared.conversionTextPreview(snapshot.rawBuffer)]
            )
            return true
        }
        startSlowConversion(client: client)
        return true
    }

    private func handleEscape(client: Any!) -> Bool {
        dismissConversionErrorHUD()
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "escape", client: client)
        if session.isSelectingCandidate {
            hideCandidatePanel()
            session.cancelCandidateSelection()
            updateMarkedText(client: client)
            return true
        }
        if session.isDirectConverting {
            _ = session.cancelDirectConversion()
            updateMarkedText(client: client)
            return true
        }
        clearComposition(client: client)
        return true
    }

    private func handleTab(client: Any!) -> Bool {
        dismissConversionErrorHUD()
        if session.isSelectingCandidate {
            let before = session.selectedCandidateIndex
            let outcome = session.handleTab { [] }
            guard outcome != .notHandled else {
                return false
            }
            updateMarkedText(client: client)
            syncCandidatePanelMovement(
                previous: false,
                before: before,
                after: session.selectedCandidateIndex
            )
            return true
        }
        guard !session.snapshot.rawBuffer.isEmpty else {
            return false
        }
        cancelActivePrewarm(resetState: false)
        cancelActiveBoundarySplit(resetTrigger: false)
        let outcome = session.handleTab {
            TyperetCandidateGenerator.generate(
                rawBuffer: session.snapshot.rawBuffer,
                userDictionaryEntries: userDictionaryStore.enabledEntries(),
                staticDictionary: TyperetStaticDictionaryStore.shared.current()
            )
        }
        guard outcome == .started else {
            return false
        }
        updateMarkedText(client: client)
        showCandidatePanel()
        return true
    }

    private func handleNextCandidate(client: Any!) -> Bool {
        let before = session.selectedCandidateIndex
        guard session.isSelectingCandidate, session.advanceCandidateSelection() else {
            return false
        }
        updateMarkedText(client: client)
        syncCandidatePanelMovement(
            previous: false,
            before: before,
            after: session.selectedCandidateIndex
        )
        return true
    }

    private func handlePreviousCandidate(client: Any!) -> Bool {
        let before = session.selectedCandidateIndex
        guard session.isSelectingCandidate, session.retreatCandidateSelection() else {
            return false
        }
        updateMarkedText(client: client)
        syncCandidatePanelMovement(
            previous: true,
            before: before,
            after: session.selectedCandidateIndex
        )
        return true
    }

    private func handleDirectConversion(
        _ mode: TyperetDirectConversionMode,
        client: Any!
    ) -> Bool {
        guard !session.snapshot.rawBuffer.isEmpty else {
            return false
        }
        dismissConversionErrorHUD()
        endDirectCommandForwarding(reason: "direct_conversion", client: client)
        let wasSelectingCandidate = session.isSelectingCandidate
        cancelActivePrewarm(resetState: false)
        cancelActiveBoundarySplit(resetTrigger: false)
        guard session.applyDirectConversion(mode) != nil else {
            return false
        }
        if wasSelectingCandidate {
            hideCandidatePanel()
        }
        updateMarkedText(client: client)
        return true
    }

    @discardableResult
    private func commitDirectConversion(client: Any!, reason: String) -> Bool {
        let rawInput = session.snapshot.rawBuffer
        guard let decision = session.commitDirectConversionAndClear() else {
            return false
        }
        let compositionID = activeCompositionID
        hideCandidatePanel()
        commit(decision.commitText, client: client)
        logCommitted(
            text: decision.commitText,
            rawInput: rawInput,
            reason: reason,
            compositionID: compositionID,
            client: client
        )
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        prewarmCoordinator.clearComposition(compositionID)
        resetPrewarmContextCache()
        activeCompositionID = nil
        editingContextReplacementSnapshot = nil
        hasCompositionMarkedText = false
        notifyBannersTypingActive(false)
        return true
    }

    @discardableResult
    private func commitSelectedCandidate(client: Any!, reason: String) -> Bool {
        let rawInput = session.snapshot.rawBuffer
        guard let decision = session.commitSelectedCandidateAndClear() else {
            return false
        }
        let compositionID = activeCompositionID
        hideCandidatePanel()
        commit(decision.commitText, client: client)
        logCommitted(
            text: decision.commitText,
            rawInput: rawInput,
            reason: reason,
            compositionID: compositionID,
            client: client
        )
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        prewarmCoordinator.clearComposition(compositionID)
        resetPrewarmContextCache()
        activeCompositionID = nil
        editingContextReplacementSnapshot = nil
        hasCompositionMarkedText = false
        notifyBannersTypingActive(false)
        return true
    }

    private func showCandidatePanel() {
        guard let activeServer = server(),
              let panel = TyperetCandidatePanelRegistry.shared.panel(for: activeServer, owner: self)
        else {
            return
        }
        isSyncingCandidatePanel = true
        defer { isSyncingCandidatePanel = false }
        if panel.isVisible() {
            panel.hide()
        }
        panel.update()
        panel.show(kIMKLocateCandidatesBelowHint)
        TyperetCandidatePanelRegistry.shared.installClickMonitorIfNeeded()
    }

    private func syncCandidatePanelMovement(
        previous: Bool,
        before: Int?,
        after: Int?,
        candidateCount: Int? = nil
    ) {
        guard let activeServer = server(),
              let panel = TyperetCandidatePanelRegistry.shared.ownedPanel(for: activeServer, owner: self),
              let before,
              let after
        else {
            return
        }
        let count = candidateCount ?? session.candidateList.count
        guard count > 1, before != after else {
            return
        }
        isSyncingCandidatePanel = true
        defer { isSyncingCandidatePanel = false }
        if !previous && after < before {
            moveCandidatePanelSelection(steps: before - after, previous: true, in: panel)
            return
        }
        if previous && after > before {
            moveCandidatePanelSelection(steps: after - before, previous: false, in: panel)
            return
        }
        let delta = abs(after - before)
        moveCandidatePanelSelection(steps: delta, previous: previous, in: panel)
    }

    private func moveCandidatePanelSelection(steps: Int, previous: Bool, in panel: IMKCandidates) {
        guard steps > 0 else {
            return
        }
        for _ in 0..<steps {
            if previous {
                panel.moveUp(self)
            } else {
                panel.moveDown(self)
            }
        }
    }

    private func hideCandidatePanel() {
        TyperetCandidatePanelRegistry.shared.hideIfOwned(for: server(), owner: self)
    }

    private func restoreCompositionAfterInputModeChange(client: Any!) {
        guard !session.snapshot.rawBuffer.isEmpty else {
            return
        }
        updateMarkedText(client: client)
    }

    private func cancelActiveBoundarySplit(resetTrigger: Bool) {
        activeBoundarySplitTask?.cancel()
        activeBoundarySplitTask = nil
        boundarySplitToken &+= 1
        if resetTrigger {
            boundarySplitterTrigger.reset()
        }
    }

    private func tryTriggerBoundarySplitIfNeeded(client: Any!) {
        guard !session.isSelectingCandidate,
              !session.isDirectConverting,
              !isAutoChunkSuspendedForComposition,
              activeBoundarySplitTask == nil,
              canSafelySpeculativelySend(client: client),
              let slowClient,
              slowClient.configuration.autoChunkEnabled,
              TyperetBoundarySplitterClient.shared.isAvailable,
              session.snapshot.cursorPosition == session.snapshot.rawBuffer.count,
              let compositionID = activeCompositionID
        else {
            return
        }
        guard let probe = boundarySplitterTrigger.nextProbe(
            lockedPrefixLength: session.lockedRawPrefixLength,
            unlockedRawSuffix: session.unlockedRawSuffix
        ) else {
            return
        }
        if currentContextEnabledSetting(), prewarmContextCompositionID != compositionID {
            let contextRead = editingContextForSlowConversion(
                client: client,
                rawInput: session.snapshot.rawBuffer
            )
            prewarmContextCompositionID = compositionID
            prewarmContextSource = contextRead.source
            compositionContextIsSecure = (contextRead.result == "secure")
            compositionBaseEditingContext = compositionContextIsSecure ? nil : contextRead.context
            prewarmEditingContext = compositionContextIsSecure
                ? nil
                : TyperetEditingContext.forChunk(
                    base: contextRead.context,
                    committedPrefix: compositionCommittedPrefix,
                    includeAfter: true
                )
            if compositionContextIsSecure {
                return
            }
        }
        let expectedSource = prewarmContextSource ?? source(from: client)
        let beforeText: String
        if currentContextEnabledSetting() && !compositionContextIsSecure {
            beforeText = TyperetEditingContext.forChunk(
                base: compositionBaseEditingContext,
                committedPrefix: compositionCommittedPrefix,
                includeAfter: false
            )?.before ?? ""
        } else {
            beforeText = ""
        }

        boundarySplitToken &+= 1
        let token = boundarySplitToken
        activeBoundarySplitTask = Task { [weak self] in
            let prediction = await TyperetBoundarySplitterClient.shared.predictSplit(
                before: beforeText,
                rawInput: probe.body
            )
            await MainActor.run {
                guard let self, self.boundarySplitToken == token else {
                    return
                }
                self.activeBoundarySplitTask = nil
                guard !Task.isCancelled,
                      self.activeCompositionID == compositionID,
                      !self.session.hasLocalConversionPreview,
                      !self.isAutoChunkSuspendedForComposition,
                      self.session.snapshot.cursorPosition == self.session.snapshot.rawBuffer.count,
                      self.session.lockedRawPrefixLength == probe.lockedPrefixLength,
                      let currentClient = self.activeInputClient(matching: expectedSource),
                      self.canSafelySpeculativelySend(client: currentClient)
                else {
                    return
                }
                guard let prediction else {
                    self.boundarySplitterTrigger.recordWait(for: probe)
                    return
                }
                if let splitIdx = prediction.splitIdx,
                   let resolved = self.boundarySplitterTrigger.makeMatch(
                       splitIdx: splitIdx,
                       probe: probe,
                       currentUnlockedRawSuffix: self.session.unlockedRawSuffix
                   ),
                   let outcome = self.session.enqueueAutoChunkSplit(
                       leadingWhitespace: resolved.leadingWhitespace,
                       match: resolved.match
                   ) {
                    self.boundarySplitterTrigger.recordSplitCommitted(
                        nextLockedPrefixLength: self.session.lockedRawPrefixLength
                    )
                    TyperetLogger.shared.info(
                        event: "auto_chunk.model_split",
                        component: "auto_chunk",
                        compositionID: compositionID,
                        requestID: outcome.request.id,
                        client: expectedSource,
                        data: [
                            "split_idx": splitIdx,
                            "body_len": probe.body.count,
                            "p_wait": prediction.pWait,
                            "p_split": prediction.pSplit,
                            "latency_ms": prediction.latencyMs,
                            "raw": TyperetLogger.shared.conversionTextPreview(outcome.request.rawInput)
                        ]
                    )
                    if outcome.startedImmediately {
                        self.cancelActivePrewarm(resetState: false)
                        self.executeConversionRequest(outcome.request, client: currentClient)
                    } else {
                        TyperetLogger.shared.debug(
                            event: "conversion.auto_chunk_queued",
                            component: "conversion",
                            compositionID: compositionID,
                            requestID: outcome.request.id,
                            client: expectedSource,
                            data: [
                                "raw": TyperetLogger.shared.conversionTextPreview(outcome.request.rawInput),
                                "queued_count": self.session.queuedConversionRequests.count
                            ]
                        )
                    }
                    return
                }
                self.boundarySplitterTrigger.recordWait(for: probe)
                TyperetLogger.shared.debug(
                    event: "auto_chunk.model_wait",
                    component: "auto_chunk",
                    compositionID: compositionID,
                    client: expectedSource,
                    data: [
                        "body_len": probe.body.count,
                        "p_wait": prediction.pWait,
                        "max_char_prob": prediction.maxCharProb,
                        "latency_ms": prediction.latencyMs
                    ]
                )
            }
        }
    }

    /// Unified safety gate for all speculative (non-Enter) sends: auto-chunk enqueue,
    /// queued auto-chunk promotion, and typing-time prewarm.
    private func canSafelySpeculativelySend(client: Any!) -> Bool {
        if refreshSecureStatusIfNeeded(client: client) {
            return false
        }
        // When context collection is enabled, defer speculative sends while the
        // background AX metadata probe for this client is still in flight (neither
        // settled metadata nor negativeHit yet).
        if currentContextEnabledSetting(),
           let inputClient = client as? IMKTextInput {
            let lookup = contextCollector.cachedMetadata(for: inputClient)
            if lookup.metadata?.isSecure == true {
                markCompositionSecure()
                return false
            }
            if lookup.metadata == nil && !lookup.negativeHit {
                return false
            }
        }
        return true
    }

    private func markCompositionSecure() {
        compositionContextIsSecure = true
        compositionBaseEditingContext = nil
        prewarmEditingContext = nil
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
    }

    private func startSlowConversion(client: Any!) {
        dismissConversionErrorHUD()
        cancelActiveBoundarySplit(resetTrigger: false)
        cancelActivePrewarm(resetState: false)
        let outcome = session.enqueueFinalEnterRequest()
        guard let request = outcome.request else {
            if outcome.alreadyPending {
                TyperetLogger.shared.debug(
                    event: "conversion.queued_for_commit",
                    component: "conversion",
                    compositionID: activeCompositionID,
                    client: source(from: client),
                    data: [
                        "raw": TyperetLogger.shared.conversionTextPreview(session.snapshot.rawBuffer),
                        "queued_count": session.queuedConversionRequests.count
                    ]
                )
            } else if !session.snapshot.rawBuffer.isEmpty {
                _ = commitCurrentComposition(client: client, reason: "whitespace_enter")
            }
            return
        }
        executeConversionRequest(request, client: client)
    }

    private func refreshSecureStatusIfNeeded(client: Any!) -> Bool {
        if compositionContextIsSecure {
            return true
        }
        // Independent of context.enabled: macOS Secure Event Input is a fast kernel/HIToolbox
        // check that catches password fields even when Accessibility context is disabled.
        if IsSecureEventInputEnabled() {
            markCompositionSecure()
            return true
        }
        // Also fail closed for password managers regardless of context/screen_terms settings.
        if let clientSource = source(from: client),
           TyperetScreenContextProvider.isSensitiveApp(bundleIdentifier: clientSource.bundleIdentifier) {
            markCompositionSecure()
            return true
        }
        guard currentContextEnabledSetting(),
              let inputClient = client as? IMKTextInput
        else {
            return false
        }
        let lookup = contextCollector.cachedMetadata(for: inputClient)
        if lookup.metadata?.isSecure == true {
            markCompositionSecure()
            return true
        }
        return false
    }

    private func executeConversionRequest(_ request: TyperetConversionRequest, client: Any!) {
        if request.kind == .directWhitespace {
            completeLocalRawRequest(request, client: client, reason: "whitespace_enter", redactLogs: false)
            return
        }
        guard let slowClient else {
            session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)
            return
        }
        let compositionID = ensureCompositionID()
        if request.kind == .autoChunk && !canSafelySpeculativelySend(client: client) {
            session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)
            return
        }
        var isSecure = refreshSecureStatusIfNeeded(client: client)
        if !isSecure,
           currentContextEnabledSetting(),
           let inputClient = client as? IMKTextInput {
            let lookup = contextCollector.cachedMetadata(for: inputClient)
            if lookup.metadata == nil && !lookup.negativeHit,
               editingContextReader.readAppMetadata(source: lookup.source)?.isSecure == true {
                markCompositionSecure()
                isSecure = true
            }
        }
        let contextRead: TyperetSlowConversionContextRead
        if isSecure {
            if request.kind == .autoChunk {
                session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)
                return
            }
            completeLocalRawRequest(request, client: client, reason: "secure_raw_commit", redactLogs: true)
            return
        } else if prewarmContextCompositionID == compositionID,
                  prewarmContextSource != nil {
            contextRead = TyperetSlowConversionContextRead(
                context: compositionBaseEditingContext,
                source: prewarmContextSource,
                result: "prewarm_cache"
            )
        } else {
            // Pass the full marked-text rawBuffer (not just the leading chunk prefix) so
            // TyperetEditingContextReader excludes the entire marked range from after-context.
            let freshRead = editingContextForSlowConversion(
                client: client,
                rawInput: session.snapshot.rawBuffer
            )
            if currentContextEnabledSetting() {
                prewarmContextCompositionID = compositionID
                prewarmContextSource = freshRead.source
                compositionContextIsSecure = (freshRead.result == "secure")
                compositionBaseEditingContext = compositionContextIsSecure ? nil : freshRead.context
                prewarmEditingContext = compositionContextIsSecure
                    ? nil
                    : TyperetEditingContext.forChunk(
                        base: freshRead.context,
                        committedPrefix: compositionCommittedPrefix,
                        includeAfter: true
                    )
                if compositionContextIsSecure {
                    markCompositionSecure()
                    if request.kind == .autoChunk {
                        session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)
                        return
                    }
                    completeLocalRawRequest(request, client: client, reason: "secure_raw_commit", redactLogs: true)
                    return
                }
            }
            contextRead = freshRead
        }
        let includeAfter = request.kind == .finalEnter
        if currentContextEnabledSetting() && !compositionContextIsSecure {
            observeAutoDictionaryContext(
                compositionID: compositionID,
                context: contextRead.context,
                source: contextRead.source
            )
        }
        let editingContext: TyperetEditingContext?
        if currentContextEnabledSetting() && !compositionContextIsSecure {
            editingContext = TyperetEditingContext.forChunk(
                base: contextRead.context,
                committedPrefix: compositionCommittedPrefix,
                includeAfter: includeAfter
            )
        } else {
            editingContext = nil
        }
        let dictionaryEntries = userDictionaryStore.enabledEntries()
        let chunkKindLabel = request.kind == .autoChunk ? "auto_chunk" : "final_enter"
        TyperetLogger.shared.info(
            event: "conversion.started",
            component: "conversion",
            compositionID: compositionID,
            requestID: request.id,
            client: contextRead.source,
            data: [
                "chunk_kind": chunkKindLabel,
                "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput),
                "context": TyperetLogger.shared.editingContextData(editingContext),
                "context_read": contextRead.logData,
                "user_dictionary_count": dictionaryEntries.count
            ]
        )
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let converted = try await slowClient.convert(
                    rawInput: request.rawInput,
                    editingContext: editingContext,
                    userDictionary: dictionaryEntries
                )
                await MainActor.run {
                    self.prewarmCoordinator.recordServerActivity()
                    guard let currentClient = self.activeInputClient(matching: contextRead.source) else {
                        let wasActive = self.session.activeConversionRequest?.id == request.id
                        self.session.cancelSlowRequest(id: request.id, rawInput: request.rawInput)
                        if wasActive {
                            self.prewarmContextCompositionID = nil
                            self.prewarmEditingContext = nil
                            self.prewarmContextSource = nil
                            self.compositionBaseEditingContext = nil
                            self.compositionCommittedPrefix = ""
                            if request.kind == .autoChunk {
                                self.isAutoChunkSuspendedForComposition = true
                            }
                        }
                        TyperetLogger.shared.error(
                            event: "conversion.failed",
                            component: "conversion",
                            compositionID: compositionID,
                            requestID: request.id,
                            client: contextRead.source,
                            data: [
                                "chunk_kind": chunkKindLabel,
                                "reason": "client_unavailable",
                                "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput)
                            ]
                        )
                        return
                    }
                    guard !self.session.hasLocalConversionPreview else {
                        TyperetLogger.shared.debug(
                            event: "conversion.discarded",
                            component: "conversion",
                            compositionID: compositionID,
                            requestID: request.id,
                            client: contextRead.source,
                            data: [
                                "chunk_kind": chunkKindLabel,
                                "reason": self.session.isSelectingCandidate
                                    ? "candidate_selection_active"
                                    : "direct_conversion_active",
                                "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput)
                            ]
                        )
                        return
                    }
                    guard let completion = self.session.completeConversionRequest(
                        id: request.id,
                        rawPrefix: request.rawPrefix,
                        commitText: converted
                    ) else {
                        TyperetLogger.shared.debug(
                            event: "conversion.discarded",
                            component: "conversion",
                            compositionID: compositionID,
                            requestID: request.id,
                            client: contextRead.source,
                            data: [
                                "chunk_kind": chunkKindLabel,
                                "reason": "stale_response",
                                "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput)
                            ]
                        )
                        return
                    }
                    let decision = completion.decision
                    let nextRequest = completion.nextRequest
                    self.dismissConversionErrorHUD()
                    self.commit(
                        decision.commitText,
                        client: currentClient,
                        replacementRange: NSRange(location: NSNotFound, length: 0)
                    )
                    self.hasCompositionMarkedText = false
                    self.compositionCommittedPrefix += decision.commitText
                    self.isAutoChunkSuspendedForComposition = false
                    TyperetLogger.shared.info(
                        event: "conversion.completed",
                        component: "conversion",
                        compositionID: compositionID,
                        requestID: request.id,
                        client: contextRead.source,
                        data: [
                            "chunk_kind": chunkKindLabel,
                            "applied": true,
                            "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput),
                            "result": TyperetLogger.shared.conversionTextPreview(decision.commitText)
                        ]
                    )
                    self.logCommitted(
                        text: decision.commitText,
                        rawInput: request.rawInput,
                        reason: request.kind == .autoChunk ? "auto_chunk_conversion" : "slow_conversion",
                        compositionID: compositionID,
                        requestID: request.id,
                        client: currentClient
                    )
                    if self.session.snapshot.rawBuffer.isEmpty && nextRequest == nil {
                        self.cancelActivePrewarm(resetState: false)
                        self.prewarmCoordinator.clearComposition(compositionID)
                        self.resetPrewarmContextCache()
                        self.session.clear()
                        self.activeCompositionID = nil
                        self.editingContextReplacementSnapshot = nil
                        self.updateMarkedText(client: currentClient)
                        self.notifyBannersTypingActive(false)
                        return
                    }
                    self.editingContextReplacementSnapshot = nil
                    self.updateMarkedText(client: currentClient)
                    if self.prewarmContextCompositionID == compositionID && !self.compositionContextIsSecure {
                        self.prewarmEditingContext = TyperetEditingContext.forChunk(
                            base: self.compositionBaseEditingContext,
                            committedPrefix: self.compositionCommittedPrefix,
                            includeAfter: true
                        )
                    }
                    if let nextRequest {
                        self.executeConversionRequest(nextRequest, client: currentClient)
                    } else {
                        self.prewarmCoordinator.clearComposition(compositionID)
                        self.tryTriggerBoundarySplitIfNeeded(client: currentClient)
                        self.triggerPrewarmIfNeeded(client: currentClient)
                    }
                }
            } catch {
                await MainActor.run {
                    let hadQueuedFinalEnter = self.session.queuedConversionRequests.contains {
                        $0.kind == .finalEnter
                    }
                    let wasActive = self.session.failConversionRequest(
                        id: request.id,
                        rawPrefix: request.rawPrefix
                    )
                    if wasActive && request.kind == .autoChunk {
                        self.isAutoChunkSuspendedForComposition = true
                    }
                    let notice = TyperetConversionErrorNotice.from(error)
                    let shouldSurfaceError = wasActive
                        && (request.kind == .finalEnter || hadQueuedFinalEnter)
                    if shouldSurfaceError,
                       let currentClient = self.activeInputClient(matching: contextRead.source) {
                        let caretRect = self.caretScreenRect(for: currentClient)
                        TyperetConversionErrorHUDController.shared.show(
                            notice,
                            caretRect: caretRect
                        )
                    }
                    TyperetLogger.shared.error(
                        event: "conversion.failed",
                        component: "conversion",
                        compositionID: compositionID,
                        requestID: request.id,
                        client: contextRead.source,
                        data: [
                            "chunk_kind": chunkKindLabel,
                            "reason": "request_failed",
                            "error_kind": notice.kind.rawValue,
                            "error": error.localizedDescription,
                            "raw": TyperetLogger.shared.conversionTextPreview(request.rawInput)
                        ]
                    )
                }
            }
        }
    }

    private func completeLocalRawRequest(
        _ request: TyperetConversionRequest,
        client: Any!,
        reason: String,
        redactLogs: Bool
    ) {
        let compositionID = activeCompositionID
        guard let completion = session.completeConversionRequest(
            id: request.id,
            rawPrefix: request.rawPrefix,
            commitText: request.rawPrefix,
            preserveRawText: true
        ) else {
            return
        }
        commit(
            completion.decision.commitText,
            client: client,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        hasCompositionMarkedText = false
        compositionCommittedPrefix += completion.decision.commitText
        if redactLogs {
            TyperetLogger.shared.info(
                event: "conversion.secure_raw_committed",
                component: "conversion",
                compositionID: compositionID,
                requestID: request.id,
                client: source(from: client),
                data: [
                    "reason": reason,
                    "raw_len": request.rawPrefix.count
                ]
            )
        } else {
            logCommitted(
                text: completion.decision.commitText,
                rawInput: request.rawInput,
                reason: reason,
                compositionID: compositionID,
                requestID: request.id,
                client: client
            )
        }
        if session.snapshot.rawBuffer.isEmpty && completion.nextRequest == nil {
            cancelActivePrewarm(resetState: false)
            prewarmCoordinator.clearComposition(compositionID)
            resetPrewarmContextCache()
            session.clear()
            activeCompositionID = nil
            editingContextReplacementSnapshot = nil
            updateMarkedText(client: client)
            notifyBannersTypingActive(false)
            return
        }
        editingContextReplacementSnapshot = nil
        updateMarkedText(client: client)
        if prewarmContextCompositionID == compositionID && !compositionContextIsSecure {
            prewarmEditingContext = TyperetEditingContext.forChunk(
                base: compositionBaseEditingContext,
                committedPrefix: compositionCommittedPrefix,
                includeAfter: true
            )
        }
        if let nextRequest = completion.nextRequest {
            executeConversionRequest(nextRequest, client: client)
        } else {
            prewarmCoordinator.clearComposition(compositionID)
            triggerPrewarmIfNeeded(client: client)
        }
    }

    private func editingContextForSlowConversion(
        client: Any!,
        rawInput: String
    ) -> TyperetSlowConversionContextRead {
        guard let inputClient = client as? IMKTextInput else {
            return TyperetSlowConversionContextRead(context: nil, source: nil, result: "no_imk_client")
        }
        let source = editingContextReader.source(from: inputClient)
        guard currentContextEnabledSetting() else {
            return TyperetSlowConversionContextRead(context: nil, source: source, result: "disabled")
        }
        let lookup = contextCollector.cachedMetadata(for: inputClient)
        if lookup.metadata?.isSecure == true {
            return TyperetSlowConversionContextRead(context: nil, source: lookup.source, result: "secure")
        }
        let screenTerms = currentScreenTermsEnabledSetting() ? (lookup.metadata?.screenTerms ?? []) : []
        let context = editingContextReader.readCursorContext(
            from: inputClient,
            rawInput: rawInput,
            appContext: lookup.metadata?.appContext ?? TyperetAppContext(),
            source: lookup.source,
            replacementSnapshot: editingContextReplacementSnapshot
        )?.withScreenTerms(screenTerms) ?? appOnlyEditingContext(source: lookup.source, metadata: lookup.metadata)
        return TyperetSlowConversionContextRead(
            context: context,
            source: lookup.source,
            result: context == nil ? "nil" : "context"
        )
    }

    private func appOnlyEditingContext(
        source: TyperetEditingContextClientSource,
        metadata: TyperetAccessibilityMetadata?
    ) -> TyperetEditingContext? {
        let context = TyperetEditingContext(
            appName: source.appName,
            appContext: metadata?.appContext ?? TyperetAppContext(),
            screenTerms: currentScreenTermsEnabledSetting() ? (metadata?.screenTerms ?? []) : []
        )
        return context.isEmpty ? nil : context
    }

    private func ensureCompositionID() -> String {
        if let activeCompositionID {
            return activeCompositionID
        }
        let compositionID = UUID().uuidString
        activeCompositionID = compositionID
        return compositionID
    }

    private func captureEditingContextReplacement(client: Any!) {
        editingContextReplacementSnapshot = nil
        guard let inputClient = client as? IMKTextInput else {
            return
        }
        let selectedRange = inputClient.selectedRange()
        guard isValidRange(selectedRange, in: inputClient), selectedRange.length > 0 else {
            return
        }
        editingContextReplacementSnapshot = TyperetEditingContextReplacementSnapshot(
            range: selectedRange,
            documentLength: Int(inputClient.length())
        )
    }

    private func isValidRange(_ range: NSRange, in client: IMKTextInput) -> Bool {
        range.location != NSNotFound
            && range.length != NSNotFound
            && range.location <= Int(client.length())
            && range.length <= Int(client.length()) - range.location
    }

    private func source(from client: Any!) -> TyperetEditingContextClientSource? {
        guard let inputClient = client as? IMKTextInput else {
            return nil
        }
        return editingContextReader.source(from: inputClient)
    }

    private func activeInputClient(
        matching expectedSource: TyperetEditingContextClientSource?
    ) -> IMKTextInput? {
        guard isServerActive,
              let inputClient = self.client(),
              let expectedSource
        else {
            return nil
        }
        let currentSource = editingContextReader.source(from: inputClient)
        guard TyperetClientIdentityMatcher.matches(
            expected: expectedSource.clientIdentity,
            current: currentSource.clientIdentity
        ) else {
            return nil
        }
        return inputClient
    }

    private func updateMarkedText(client: Any!) {
        guard let inputClient = client as? IMKTextInput else {
            return
        }
        let text = session.displayText()
        let selection = NSRange(location: session.displayCursorUTF16Offset(), length: 0)
        if text.isEmpty {
            removeOwnedCompositionMarkedText(client: inputClient)
            return
        }
        inputClient.setMarkedText(
            text,
            selectionRange: selection,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        hasCompositionMarkedText = true
    }

    private func removeOwnedCompositionMarkedText(client: Any!) {
        guard hasCompositionMarkedText,
              let inputClient = client as? IMKTextInput
        else {
            return
        }
        let markedRange = inputClient.markedRange()
        guard markedRange.location != NSNotFound,
              markedRange.length != NSNotFound,
              markedRange.length > 0
        else {
            hasCompositionMarkedText = false
            return
        }
        inputClient.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: markedRange
        )
        hasCompositionMarkedText = false
    }

    private func clearComposition(client: Any!, notifyClient: Bool = true) {
        dismissConversionErrorHUD()
        hideCandidatePanel()
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        prewarmCoordinator.clearComposition(activeCompositionID)
        resetPrewarmContextCache()
        session.clear()
        activeCompositionID = nil
        editingContextReplacementSnapshot = nil
        if notifyClient {
            updateMarkedText(client: client)
        } else {
            hasCompositionMarkedText = false
        }
        notifyBannersTypingActive(false)
    }

    @discardableResult
    private func commitCurrentComposition(client: Any!, reason: String) -> Bool {
        dismissConversionErrorHUD()
        let rawInput = session.snapshot.rawBuffer
        guard let decision = session.enterDecision() else {
            return false
        }
        let compositionID = activeCompositionID
        _ = session.clear()
        hideCandidatePanel()
        commit(decision.commitText, client: client)
        logCommitted(
            text: decision.commitText,
            rawInput: rawInput,
            reason: reason,
            compositionID: compositionID,
            client: client
        )
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        prewarmCoordinator.clearComposition(compositionID)
        resetPrewarmContextCache()
        activeCompositionID = nil
        editingContextReplacementSnapshot = nil
        hasCompositionMarkedText = false
        notifyBannersTypingActive(false)
        return true
    }

    private func commitMarkdownDirectPrefixIfNeeded(client: Any!) -> Bool {
        let rawInput = session.snapshot.rawBuffer
        guard isMarkdownDirectPrefixCandidate(rawInput) else {
            return false
        }
        guard let inputClient = client as? IMKTextInput else {
            return false
        }
        guard let beforeCursor = editingContextReader.readMarkdownBeforeContext(from: inputClient, rawInput: rawInput) else {
            return false
        }
        let isLineStart = isLineStart(beforeCursor)
        let isCheckboxContinuation = isMarkdownCheckboxContinuation(beforeCursor)
        guard let decision = session.commitMarkdownDirectPrefixAndClear(
            isLineStart: isLineStart,
            isCheckboxContinuation: isCheckboxContinuation
        ) else {
            return false
        }
        commit(decision.commitText, client: client)
        let compositionID = activeCompositionID
        TyperetLogger.shared.info(
            event: "markdown.direct_committed",
            component: "markdown",
            compositionID: compositionID,
            client: source(from: client),
            data: [
                "raw": TyperetLogger.shared.textPreview(rawInput),
                "commit": TyperetLogger.shared.textPreview(decision.commitText),
                "line_start": isLineStart,
                "checkbox_continuation": isCheckboxContinuation,
                "no_ax_sync": true
            ]
        )
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: false)
        prewarmCoordinator.clearComposition(compositionID)
        resetPrewarmContextCache()
        activeCompositionID = nil
        editingContextReplacementSnapshot = nil
        hasCompositionMarkedText = false
        notifyBannersTypingActive(false)
        return true
    }

    private func commit(_ text: String, client: Any!) {
        commit(
            text,
            client: client,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private func commit(
        _ text: String,
        client: Any!,
        replacementRange: NSRange
    ) {
        guard let inputClient = client as? IMKTextInput else {
            return
        }
        inputClient.insertText(text, replacementRange: replacementRange)
    }

    private func loadSlowClient() -> TyperetFTClient? {
        do {
            let configuration = try TyperetFTConfiguration.load()
            return TyperetFTClient(configuration: configuration)
        } catch {
            TyperetLogger.shared.error(
                event: "typeretft.unavailable",
                component: "conversion",
                data: ["error": error.localizedDescription]
            )
            return nil
        }
    }

    private func syncConfigurationFromDiskIfNeeded() {
        guard let configuration = try? TyperetFTConfiguration.load() else {
            return
        }
        if slowClient?.configuration != configuration {
            reloadSlowClient(with: configuration)
        } else {
            TyperetLogger.shared.logScreenTerms = currentScreenTermsDebugLogSetting()
        }
    }

    private func reloadSlowClient(with configuration: TyperetFTConfiguration? = nil) {
        session.invalidatePendingConversions()
        cancelActiveBoundarySplit(resetTrigger: true)
        cancelActivePrewarm(resetState: true)
        resetPrewarmContextCache()
        slowClient = configuration.map { TyperetFTClient(configuration: $0) } ?? loadSlowClient()
        if slowClient?.configuration.autoChunkEnabled == true {
            TyperetBoundarySplitterClient.shared.warmupIfAvailable()
        }
        applyContextCollectionSetting()
    }

    private func cancelActivePrewarm(resetState: Bool) {
        activePrewarmTask?.cancel()
        activePrewarmTask = nil
        activePrewarmToken = nil
        if resetState {
            prewarmCoordinator.reset()
        }
    }

    private func resetPrewarmContextCache() {
        prewarmContextCompositionID = nil
        prewarmEditingContext = nil
        prewarmContextSource = nil
        compositionBaseEditingContext = nil
        compositionContextIsSecure = false
        compositionCommittedPrefix = ""
        isAutoChunkSuspendedForComposition = false
    }

    private func triggerPrewarmIfNeeded(client: Any!) {
        guard !session.isSelectingCandidate,
              let slowClient,
              !session.isDirectConverting,
              let compositionID = activeCompositionID
        else {
            return
        }
        guard !session.hasPendingConversion,
              canSafelySpeculativelySend(client: client)
        else {
            return
        }
        let rawInput = session.snapshot.rawBuffer
        let idleWakeup = prewarmCoordinator.isIdleWakeup()
        let requiredRawLength = idleWakeup ? 1 : prewarmCoordinator.minRawLength
        guard rawInput.count >= requiredRawLength else {
            return
        }
        let editingContext: TyperetEditingContext?
        let contextSource: TyperetEditingContextClientSource?
        if currentContextEnabledSetting() {
            if refreshSecureStatusIfNeeded(client: client) {
                return
            }
            if prewarmContextCompositionID != compositionID {
                let contextRead = editingContextForSlowConversion(
                    client: client,
                    rawInput: rawInput
                )
                prewarmContextCompositionID = compositionID
                compositionContextIsSecure = (contextRead.result == "secure")
                compositionBaseEditingContext = compositionContextIsSecure ? nil : contextRead.context
                prewarmEditingContext = compositionContextIsSecure
                    ? nil
                    : TyperetEditingContext.forChunk(
                        base: contextRead.context,
                        committedPrefix: compositionCommittedPrefix,
                        includeAfter: true
                    )
                prewarmContextSource = contextRead.source
                if compositionContextIsSecure {
                    return
                }
            }
            if compositionContextIsSecure {
                return
            }
            editingContext = prewarmEditingContext
            contextSource = prewarmContextSource ?? source(from: client)
        } else if idleWakeup {
            if refreshSecureStatusIfNeeded(client: client) {
                return
            }
            editingContext = nil
            contextSource = source(from: client)
        } else {
            return
        }
        if editingContext == nil && !idleWakeup {
            return
        }
        guard let trigger = prewarmCoordinator.shouldTrigger(
            compositionID: compositionID,
            rawInput: rawInput,
            editingContext: editingContext
        ) else {
            return
        }

        activePrewarmTask?.cancel()
        let taskToken = UUID()
        activePrewarmToken = taskToken
        TyperetLogger.shared.debug(
            event: "prewarm.started",
            component: "prewarm",
            compositionID: compositionID,
            client: contextSource,
            data: [
                "raw_len": rawInput.count,
                "force": trigger.force,
                "context": TyperetLogger.shared.editingContextData(editingContext)
            ]
        )
        let startedAt = DispatchTime.now().uptimeNanoseconds
        activePrewarmTask = Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                Task { @MainActor [weak self] in
                    guard let self, self.activePrewarmToken == taskToken else {
                        return
                    }
                    self.activePrewarmTask = nil
                    self.activePrewarmToken = nil
                }
            }
            do {
                let result = try await slowClient.prewarm(
                    editingContext: editingContext,
                    force: trigger.force
                )
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
                await MainActor.run {
                    switch result {
                    case .warmed(let cachedTokens):
                        self.prewarmCoordinator.recordSuccess(fingerprint: trigger.fingerprint)
                        var data: [String: Any] = [
                            "status": "warmed",
                            "elapsed_ms": String(format: "%.1f", elapsedMs),
                            "force": trigger.force
                        ]
                        if let cachedTokens {
                            data["cached_tokens"] = cachedTokens
                        }
                        TyperetLogger.shared.debug(
                            event: "prewarm.completed",
                            component: "prewarm",
                            compositionID: compositionID,
                            client: contextSource,
                            data: data
                        )
                    case .skipped:
                        self.prewarmCoordinator.recordServerActivity()
                        TyperetLogger.shared.debug(
                            event: "prewarm.completed",
                            component: "prewarm",
                            compositionID: compositionID,
                            client: contextSource,
                            data: [
                                "status": "skipped",
                                "elapsed_ms": String(format: "%.1f", elapsedMs),
                                "force": trigger.force
                            ]
                        )
                    case .unsupported:
                        self.prewarmCoordinator.recordUnsupported()
                        TyperetLogger.shared.debug(
                            event: "prewarm.completed",
                            component: "prewarm",
                            compositionID: compositionID,
                            client: contextSource,
                            data: ["status": "unsupported"]
                        )
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                    return
                }
                await MainActor.run {
                    TyperetLogger.shared.debug(
                        event: "prewarm.failed",
                        component: "prewarm",
                        compositionID: compositionID,
                        client: contextSource,
                        data: ["error": error.localizedDescription]
                    )
                }
            }
        }
    }

    private func applyContextCollectionSetting() {
        contextCollector.setEnabled(currentContextEnabledSetting())
        contextCollector.setScreenTermsEnabled(currentScreenTermsEnabledSetting())
        TyperetLogger.shared.logScreenTerms = currentScreenTermsDebugLogSetting()
    }

    private func currentContextEnabledSetting() -> Bool {
        if let slowClient {
            return slowClient.configuration.contextEnabled
        }
        return (try? TyperetFTConfiguration.load().contextEnabled) ?? true
    }

    private func currentScreenTermsEnabledSetting() -> Bool {
        if let slowClient {
            return slowClient.configuration.screenTermsEnabled
        }
        return (try? TyperetFTConfiguration.load().screenTermsEnabled) ?? false
    }

    private func currentScreenTermsDebugLogSetting() -> Bool {
        if let slowClient {
            return slowClient.configuration.screenTermsEnabled && slowClient.configuration.screenTermsDebugLog
        }
        guard let config = try? TyperetFTConfiguration.load() else {
            return false
        }
        return config.screenTermsEnabled && config.screenTermsDebugLog
    }

    private func currentAutoDictionaryEnabledSetting() -> Bool {
        if let slowClient {
            return slowClient.configuration.autoDictionaryEnabled
        }
        return (try? TyperetFTConfiguration.load().autoDictionaryEnabled) ?? true
    }

    private func observeAutoDictionaryContext(
        compositionID: String?,
        context: TyperetEditingContext?,
        source: TyperetEditingContextClientSource?
    ) {
        let appKey: String
        if let bundleIdentifier = source?.bundleIdentifier, !bundleIdentifier.isEmpty {
            appKey = bundleIdentifier
        } else {
            appKey = source?.appName ?? context?.appName ?? ""
        }
        TyperetAutoDictionaryCoordinator.shared.observeAsync(
            compositionID: compositionID,
            editingContext: context,
            appKey: appKey,
            enabled: currentAutoDictionaryEnabledSetting()
        )
    }

    private func shouldRedactInputLog(client: Any!) -> Bool {
        if refreshSecureStatusIfNeeded(client: client) {
            return true
        }
        if currentContextEnabledSetting(),
           let inputClient = client as? IMKTextInput {
            let lookup = contextCollector.cachedMetadata(for: inputClient)
            if lookup.metadata == nil && !lookup.negativeHit {
                return true
            }
        }
        return false
    }

    private func logRawBufferTrace(
        operation: String,
        beforeRaw: String,
        afterRaw: String,
        insertedText: String?,
        client: Any!
    ) {
        notifyBannersTypingActive(!afterRaw.isEmpty)
        let isRedacted = shouldRedactInputLog(client: client)
        var data: [String: Any] = [
            "operation": operation,
            "before_len": beforeRaw.count,
            "after_len": afterRaw.count,
            "cursor_position": session.snapshot.cursorPosition
        ]
        if isRedacted {
            data["redacted"] = true
        } else {
            data["before_raw"] = TyperetLogger.shared.textPreview(beforeRaw)
            data["after_raw"] = TyperetLogger.shared.textPreview(afterRaw)
            if let insertedText {
                data["inserted"] = TyperetLogger.shared.textPreview(insertedText)
            }
        }
        TyperetLogger.shared.info(
            event: "input.raw_changed",
            component: "input",
            compositionID: activeCompositionID,
            client: source(from: client),
            data: data
        )
    }

    private func logEnterPressed(snapshot: TyperetInputSnapshot, client: Any!) {
        let isRedacted = shouldRedactInputLog(client: client)
        let activeSlowRequestID: Any = snapshot.activeSlowRawInput == snapshot.rawBuffer
            ? snapshot.activeSlowRequestID
            : NSNull()
        var data: [String: Any] = [
            "raw_len": snapshot.rawBuffer.count,
            "cursor_position": snapshot.cursorPosition,
            "active_slow_request_id": activeSlowRequestID
        ]
        if isRedacted {
            data["redacted"] = true
        } else {
            data["raw"] = TyperetLogger.shared.textPreview(snapshot.rawBuffer)
        }
        TyperetLogger.shared.info(
            event: "input.enter_pressed",
            component: "input",
            compositionID: activeCompositionID,
            client: source(from: client),
            data: data
        )
    }

    private func logCommitted(
        text: String,
        rawInput: String,
        reason: String,
        compositionID: String?,
        requestID: Int? = nil,
        client: Any!
    ) {
        let clientSource = source(from: client)
        TyperetLogger.shared.info(
            event: "conversion.committed",
            component: "conversion",
            compositionID: compositionID,
            requestID: requestID,
            client: clientSource,
            data: [
                "reason": reason,
                "commit": TyperetLogger.shared.conversionTextPreview(text)
            ]
        )
        guard let event = postCommitCorrectionTracker.recordCommit(
            compositionID: compositionID,
            rawInput: rawInput,
            committedText: text,
            commitReason: reason,
            clientIdentity: clientSource?.clientIdentity
        ) else {
            return
        }
        logPostCommitCorrection(event, clientSource: clientSource)
    }

    private func logPostCommitCorrection(
        _ event: TyperetPostCommitCorrectionEvent,
        clientSource: TyperetEditingContextClientSource?
    ) {
        TyperetLogger.shared.info(
            event: "conversion.post_commit_correction",
            component: "conversion",
            compositionID: event.newCompositionID,
            client: clientSource,
            data: [
                "prev_composition_id": event.prevCompositionID ?? NSNull(),
                "new_composition_id": event.newCompositionID ?? NSNull(),
                "elapsed_ms": event.elapsedMs,
                "first_delete_ms": event.firstDeleteMs,
                "deleted_chars": event.deletedChars,
                "prev_committed_len": event.prevCommittedLen,
                "new_committed_len": event.newCommittedLen,
                "new_commit_reason": event.newCommitReason,
                "same_raw": event.sameRaw,
                "kana_distance": event.kanaDistance,
                "kana_overlap_ratio": event.kanaOverlapRatio,
                "surface_changed": event.surfaceChanged,
                "likely_forced_correction": event.likelyForcedCorrection,
                "prev_raw_preview": TyperetLogger.shared.conversionTextPreview(event.prevRaw),
                "prev_text_preview": TyperetLogger.shared.conversionTextPreview(event.prevCommittedText),
                "new_raw_preview": TyperetLogger.shared.conversionTextPreview(event.newRaw),
                "new_text_preview": TyperetLogger.shared.conversionTextPreview(event.newCommittedText)
            ]
        )
    }

    private func isInsertableASCII(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value <= 0x7E
        }
    }

    private func isDeleteForward(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        guard disallowed.isEmpty else {
            return false
        }
        if keyCode == UInt16(kVK_ForwardDelete) {
            return !modifiers.contains(.control)
        }
        if !modifiers.contains(.control),
           characters.unicodeScalars.count == 1,
           let scalar = characters.unicodeScalars.first,
           Int(scalar.value) == NSDeleteFunctionKey {
            return true
        }
        return modifiers.contains(.control)
            && (characters == "\u{4}"
                || (keyCode == UInt16(kVK_ANSI_D) && characters.isEmpty))
    }

    private func isDeleteToEndOfLine(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        guard disallowed.isEmpty, modifiers.contains(.control) else {
            return false
        }
        return characters == "\u{b}"
            || (keyCode == UInt16(kVK_ANSI_K) && characters.isEmpty)
    }

    private func isDeleteToBeginningOfLine(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        guard disallowed.isEmpty, modifiers.contains(.control) else {
            return false
        }
        return characters == "\u{15}"
            || (keyCode == UInt16(kVK_ANSI_U) && characters.isEmpty)
    }

    private func isControlCancel(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        guard disallowed.isEmpty, modifiers.contains(.control) else {
            return false
        }
        return characters == "\u{7}"
            || (keyCode == UInt16(kVK_ANSI_G) && characters.isEmpty)
    }

    private func isMoveLeft(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        if keyCode == 123 {
            return disallowed.isEmpty && !modifiers.contains(.control)
        }
        return disallowed.isEmpty
            && modifiers.contains(.control)
            && keyCode == 11
            && (characters.isEmpty || characters == "\u{2}")
    }

    private func isMoveRight(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        if keyCode == 124 {
            return disallowed.isEmpty && !modifiers.contains(.control)
        }
        return disallowed.isEmpty
            && modifiers.contains(.control)
            && keyCode == 3
            && (characters.isEmpty || characters == "\u{6}")
    }

    private func isMoveToStart(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        if keyCode == 115 {
            return disallowed.isEmpty && !modifiers.contains(.control)
        }
        return disallowed.isEmpty
            && modifiers.contains(.control)
            && keyCode == 0
            && (characters.isEmpty || characters == "\u{1}")
    }

    private func isMoveToEnd(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .option, .shift])
        if keyCode == 119 {
            return disallowed.isEmpty && !modifiers.contains(.control)
        }
        return disallowed.isEmpty
            && modifiers.contains(.control)
            && keyCode == 14
            && (characters.isEmpty || characters == "\u{5}")
    }

    private func isEnter(characters: String, keyCode: UInt16) -> Bool {
        keyCode == 36 || keyCode == 76 || characters == "\r" || characters == "\n"
    }

    private func isJISKanaKey(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .control, .option, .shift])
        guard disallowed.isEmpty else {
            return false
        }
        return keyCode == 104 || characters == "\u{10}"
    }

    private func directConversionMode(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) -> TyperetDirectConversionMode? {
        let disallowed = modifiers.intersection([.command, .control, .option, .shift])
        guard disallowed.isEmpty else {
            return nil
        }
        switch keyCode {
        case UInt16(kVK_F6):
            return .hiragana
        case UInt16(kVK_F7):
            return .fullwidthKatakana
        case UInt16(kVK_F8):
            return .halfwidthKatakana
        case UInt16(kVK_F9):
            return .fullwidthAlphanumeric
        default:
            break
        }
        guard characters.unicodeScalars.count == 1,
              let scalar = characters.unicodeScalars.first
        else {
            return nil
        }
        switch Int(scalar.value) {
        case NSF6FunctionKey:
            return .hiragana
        case NSF7FunctionKey:
            return .fullwidthKatakana
        case NSF8FunctionKey:
            return .halfwidthKatakana
        case NSF9FunctionKey:
            return .fullwidthAlphanumeric
        default:
            return nil
        }
    }

    private func isShiftSpace(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let disallowed = modifiers.intersection([.command, .control, .option])
        guard disallowed.isEmpty, modifiers.contains(.shift) else {
            return false
        }
        return keyCode == 49 || characters == " "
    }

    private func shouldForwardDirectCommandInput(characters: String, client: Any!) -> Bool {
        guard session.snapshot.rawBuffer.isEmpty,
              isInsertableASCII(characters)
        else {
            return false
        }
        let inputClient = client as? IMKTextInput
        let source = source(from: client)
        let clientIdentifier = source.flatMap { directCommandClientIdentifier($0) }
        let selectedRange = inputClient?.selectedRange()
        let cursorLocation = directCommandCursorLocation(selectedRange)
        if isDirectCommandPrefix(characters) {
            endDirectCommandForwarding(reason: "new_prefix", client: client)
            var isTracking = false
            if let inputClient,
               let clientIdentifier,
               let cursorLocation,
               isDirectCommandTokenBoundary(inputClient, selectedRange: selectedRange) {
                directCommandForwardingState = TyperetDirectCommandForwardingState(
                    clientIdentifier: clientIdentifier,
                    cursorLocation: cursorLocation,
                    forwardedUTF16Length: characters.utf16.count
                )
                isTracking = directCommandForwardingState != nil
            }
            logDirectCommandForward(
                reason: "prefix",
                isTracking: isTracking,
                cursorLocation: cursorLocation,
                client: client
            )
            if TyperetInputSession.shouldEndDirectCommandForwarding(after: characters) {
                endDirectCommandForwarding(reason: "whitespace", client: client)
            }
            return true
        }

        if var state = directCommandForwardingState {
            if let clientIdentifier,
               let cursorLocation,
               state.accepts(
                   clientIdentifier: clientIdentifier,
                   cursorLocation: cursorLocation
               ) {
                state.recordForwardedUTF16Length(characters.utf16.count)
                directCommandForwardingState = state
                logDirectCommandForward(
                    reason: "tracked",
                    isTracking: true,
                    cursorLocation: cursorLocation,
                    client: client
                )
                if TyperetInputSession.shouldEndDirectCommandForwarding(after: characters) {
                    endDirectCommandForwarding(reason: "whitespace", client: client)
                }
                return true
            }
            let reason = state.clientIdentifier == clientIdentifier
                ? "cursor_mismatch"
                : "client_changed"
            endDirectCommandForwarding(reason: reason, client: client)
        }

        guard let inputClient,
              let clientIdentifier,
              let cursorLocation
        else {
            return false
        }
        guard isDirectCommandLineContext(inputClient) else {
            return false
        }
        directCommandForwardingState = TyperetDirectCommandForwardingState(
            clientIdentifier: clientIdentifier,
            cursorLocation: cursorLocation,
            forwardedUTF16Length: characters.utf16.count
        )
        logDirectCommandForward(
            reason: "context",
            isTracking: directCommandForwardingState != nil,
            cursorLocation: cursorLocation,
            client: client
        )
        if TyperetInputSession.shouldEndDirectCommandForwarding(after: characters) {
            endDirectCommandForwarding(reason: "whitespace", client: client)
        }
        return true
    }

    private func isDirectCommandPrefix(_ characters: String) -> Bool {
        guard let first = characters.first else {
            return false
        }
        return first == "/" || first == "$" || first == "@"
    }

    private func directCommandClientIdentifier(
        _ source: TyperetEditingContextClientSource
    ) -> String? {
        TyperetClientIdentityMatcher.directCommandIdentifier(source.clientIdentity)
    }

    private func directCommandCursorLocation(_ range: NSRange?) -> Int? {
        guard let range,
              range.location != NSNotFound,
              range.length == 0
        else {
            return nil
        }
        return range.location
    }

    private func isDirectCommandTokenBoundary(
        _ inputClient: IMKTextInput,
        selectedRange: NSRange?
    ) -> Bool {
        guard let cursorLocation = directCommandCursorLocation(selectedRange) else {
            return false
        }
        guard cursorLocation > 0 else {
            return TyperetInputSession.isDirectCommandTokenBoundary(beforePrefix: "")
        }
        let range = NSRange(location: cursorLocation - 1, length: 1)
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let beforePrefix: String
        if let direct = inputClient.string(from: range, actualRange: &actualRange) {
            guard actualRange == range, direct.utf16.count == 1 else {
                return false
            }
            beforePrefix = direct
        } else if let attributed = inputClient.attributedSubstring(from: range)?.string {
            guard attributed.utf16.count == 1 else {
                return false
            }
            beforePrefix = attributed
        } else {
            return false
        }
        return TyperetInputSession.isDirectCommandTokenBoundary(beforePrefix: beforePrefix)
    }

    private func logDirectCommandForward(
        reason: String,
        isTracking: Bool,
        cursorLocation: Int?,
        client: Any!
    ) {
        TyperetLogger.shared.info(
            event: "input.direct_command_forwarded",
            component: "input",
            client: source(from: client),
            data: [
                "reason": reason,
                "tracking": isTracking,
                "cursor_location": cursorLocation ?? NSNull()
            ]
        )
    }

    private func endDirectCommandForwarding(reason: String, client: Any!) {
        guard let state = directCommandForwardingState else {
            return
        }
        directCommandForwardingState = nil
        TyperetLogger.shared.info(
            event: "input.direct_command_ended",
            component: "input",
            client: source(from: client),
            data: [
                "reason": reason,
                "previous_cursor_location": state.previousCursorLocation,
                "expected_cursor_location": state.expectedCursorLocation
            ]
        )
    }

    private func isDirectCommandLineContext(_ inputClient: IMKTextInput) -> Bool {
        let selectedRange = inputClient.selectedRange()
        guard selectedRange.location != NSNotFound,
              selectedRange.location > 0
        else {
            return false
        }
        let length = min(selectedRange.location, 256)
        let range = NSRange(location: selectedRange.location - length, length: length)
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let beforeCursor = inputClient.string(from: range, actualRange: &actualRange)
            ?? inputClient.attributedSubstring(from: range)?.string
            ?? ""
        return TyperetInputSession.isDirectCommandTokenContext(beforeCursor: beforeCursor)
    }

    private func isLineStart(_ beforeCursor: String) -> Bool {
        beforeCursor.isEmpty || beforeCursor.hasSuffix("\n") || beforeCursor.hasSuffix("\r")
    }

    private func isMarkdownCheckboxContinuation(_ beforeCursor: String) -> Bool {
        beforeCursor.components(separatedBy: .newlines).last == "- "
    }

    private func isMarkdownDirectPrefixCandidate(_ rawInput: String) -> Bool {
        switch rawInput {
        case "# ", "## ", "### ", "- ", "* ", "> ", "1. ", "[ ] ":
            return true
        default:
            return false
        }
    }

    private func isBracketReplaceHotkey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let disallowed = modifiers.intersection([.command, .option])
        guard disallowed.isEmpty,
              modifiers.contains(.control),
              modifiers.contains(.shift)
        else {
            return false
        }
        return keyCode == 15
    }

    private func startBracketPicker(client sender: Any!) -> Bool {
        guard session.snapshot.rawBuffer.isEmpty,
              let inputClient = sender as? IMKTextInput
        else {
            return false
        }
        if contextCollector.cachedMetadata(for: inputClient).metadata?.isSecure == true {
            return false
        }
        guard let target = editingContextReader.readBracketTarget(from: inputClient),
              let pickerSession = TyperetBracketPickerSession(target: target)
        else {
            return false
        }
        postCommitCorrectionTracker.reset()
        endDirectCommandForwarding(reason: "bracket_picker_started", client: sender)
        bracketPickerSession = pickerSession
        setBracketMarkedText(
            pickerSession.selectedMarkedText,
            replacementRange: target.initialMarkedReplacementRange,
            client: inputClient
        )
        showCandidatePanel()
        TyperetLogger.shared.info(
            event: "bracket.picker_opened",
            component: "bracket",
            client: source(from: sender),
            data: [
                "source_pair": target.pair.displayPair,
                "paired": target.hasMatchingPair,
                "marked_mode": target.preferredMarkedMode == .fullSpan ? "full_span" : "anchor_only"
            ]
        )
        return true
    }

    private func handleBracketPickerKeyInput(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        client sender: Any!
    ) -> Bool {
        guard var pickerSession = bracketPickerSession else {
            return false
        }
        let nonShiftModifiers = modifiers.intersection([.command, .control, .option])
        let allModifiers = modifiers.intersection([.command, .control, .option, .shift])

        if (keyCode == 53 && nonShiftModifiers.isEmpty)
            || isControlCancel(characters: characters, keyCode: keyCode, modifiers: modifiers) {
            cancelBracketPicker(client: sender)
            return true
        }
        if isBracketReplaceHotkey(keyCode: keyCode, modifiers: modifiers) {
            advanceBracketPickerSelection(previous: false, pickerSession: &pickerSession, client: sender)
            return true
        }
        let isTabKey = keyCode == 48 || characters == "\t"
        let isBacktabCharacter = characters == "\u{19}"
        if (isTabKey || isBacktabCharacter) && nonShiftModifiers.isEmpty {
            advanceBracketPickerSelection(
                previous: isBacktabCharacter || modifiers.contains(.shift),
                pickerSession: &pickerSession,
                client: sender
            )
            return true
        }
        if allModifiers.isEmpty && keyCode == 125 {
            advanceBracketPickerSelection(previous: false, pickerSession: &pickerSession, client: sender)
            return true
        }
        if allModifiers.isEmpty && keyCode == 126 {
            advanceBracketPickerSelection(previous: true, pickerSession: &pickerSession, client: sender)
            return true
        }
        let isControlNext = modifiers.contains(.control)
            && modifiers.intersection([.command, .option, .shift]).isEmpty
            && keyCode == 45
        if isControlNext {
            advanceBracketPickerSelection(previous: false, pickerSession: &pickerSession, client: sender)
            return true
        }
        let isControlPrev = modifiers.contains(.control)
            && modifiers.intersection([.command, .option, .shift]).isEmpty
            && keyCode == 35
        if isControlPrev {
            advanceBracketPickerSelection(previous: true, pickerSession: &pickerSession, client: sender)
            return true
        }
        if nonShiftModifiers.isEmpty && (isEnter(characters: characters, keyCode: keyCode) || keyCode == 49 || characters == " ") {
            commitBracketPickerSelection(pair: pickerSession.selectedPair, client: sender)
            return true
        }
        if allModifiers.isEmpty,
           characters.count == 1,
           let digit = Int(characters),
           let digitPair = pickerSession.pair(forDigit: digit) {
            commitBracketPickerSelection(pair: digitPair, client: sender)
            return true
        }

        cancelBracketPicker(client: sender)
        return false
    }

    private func handleBracketPickerCommand(selector: Selector, client sender: Any!) -> Bool {
        guard var pickerSession = bracketPickerSession else {
            return false
        }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertParagraphSeparator(_:)):
            commitBracketPickerSelection(pair: pickerSession.selectedPair, client: sender)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelBracketPicker(client: sender)
            return true
        case #selector(NSResponder.moveDown(_:)),
             #selector(NSResponder.insertTab(_:)):
            advanceBracketPickerSelection(previous: false, pickerSession: &pickerSession, client: sender)
            return true
        case #selector(NSResponder.moveUp(_:)),
             #selector(NSResponder.insertBacktab(_:)):
            advanceBracketPickerSelection(previous: true, pickerSession: &pickerSession, client: sender)
            return true
        default:
            cancelBracketPicker(client: sender)
            return false
        }
    }

    private func advanceBracketPickerSelection(
        previous: Bool,
        pickerSession: inout TyperetBracketPickerSession,
        client sender: Any!
    ) {
        let before = pickerSession.selectedIndex
        if previous {
            pickerSession.selectPrevious()
        } else {
            pickerSession.selectNext()
        }
        bracketPickerSession = pickerSession
        updateBracketMarkedText(pickerSession.selectedMarkedText, client: sender)
        syncCandidatePanelMovement(
            previous: previous,
            before: before,
            after: pickerSession.selectedIndex,
            candidateCount: pickerSession.candidates.count
        )
    }

    private func setBracketMarkedText(
        _ text: String,
        replacementRange: NSRange,
        client inputClient: IMKTextInput
    ) {
        let selection = NSRange(location: (text as NSString).length, length: 0)
        inputClient.setMarkedText(
            text,
            selectionRange: selection,
            replacementRange: replacementRange
        )
    }

    private func updateBracketMarkedText(_ text: String, client sender: Any!) {
        guard let inputClient = sender as? IMKTextInput else {
            return
        }
        setBracketMarkedText(
            text,
            replacementRange: NSRange(location: NSNotFound, length: 0),
            client: inputClient
        )
    }

    private func commitBracketPickerSelection(pair: TyperetBracketPair, client sender: Any!) {
        guard let pickerSession = bracketPickerSession else {
            return
        }
        bracketPickerSession = nil
        hideCandidatePanel()
        guard let inputClient = sender as? IMKTextInput else {
            return
        }
        let target = pickerSession.target
        let commitText = target.markedText(for: pair)
        inputClient.insertText(
            commitText,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        if let opposite = target.oppositeBracketUpdate(for: pair),
           let currentOpposite = editingContextReader.readExactText(
               from: opposite.range,
               client: inputClient
           ),
           currentOpposite == opposite.expectedOriginal {
            inputClient.insertText(opposite.replacement, replacementRange: opposite.range)
        }

        TyperetLogger.shared.info(
            event: "bracket.replaced",
            component: "bracket",
            client: source(from: sender),
            data: [
                "source_pair": target.pair.displayPair,
                "target_pair": pair.displayPair,
                "paired": target.hasMatchingPair
            ]
        )
    }

    private func cancelBracketPicker(client sender: Any!) {
        guard let pickerSession = bracketPickerSession else {
            return
        }
        bracketPickerSession = nil
        hideCandidatePanel()
        guard let inputClient = sender as? IMKTextInput else {
            return
        }
        inputClient.insertText(
            pickerSession.target.originalMarkedText,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private func dismissConversionErrorHUD() {
        TyperetConversionErrorHUDController.shared.dismiss(animated: false)
    }

    private func caretScreenRect(for client: Any!) -> CGRect? {
        guard let inputClient = client as? IMKTextInput else {
            return nil
        }
        let markedRange = inputClient.markedRange()
        let queryRange: NSRange
        if markedRange.location != NSNotFound
            && markedRange.length != NSNotFound
            && markedRange.length > 0 {
            queryRange = NSRange(location: markedRange.location, length: 1)
        } else {
            let selectedRange = inputClient.selectedRange()
            guard selectedRange.location != NSNotFound else {
                return nil
            }
            queryRange = NSRange(location: selectedRange.location, length: 0)
        }
        var actualRange = NSRange(location: NSNotFound, length: 0)
        return inputClient.firstRect(forCharacterRange: queryRange, actualRange: &actualRange)
    }

    private func dismissBracketPicker() {
        guard bracketPickerSession != nil else {
            return
        }
        bracketPickerSession = nil
        hideCandidatePanel()
    }
}

private extension TyperetEditingContextClientSource {
    var clientIdentity: TyperetClientIdentity {
        TyperetClientIdentity(
            bundleIdentifier: bundleIdentifier,
            processIdentifier: processIdentifier
        )
    }
}
