import AppKit
import ApplicationServices
import TyperetInputMethodCore
import UniformTypeIdentifiers

private final class TyperetSettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.contains(.command),
              let character = event.charactersIgnoringModifiers?.lowercased(),
              let action = Self.editAction(for: character)
        else {
            return super.performKeyEquivalent(with: event)
        }
        if NSApp.sendAction(action, to: nil, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func editAction(for character: String) -> Selector? {
        switch character {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        default: nil
        }
    }
}

private final class TyperetHelpButton: NSButton {
    private let faqURL: URL
    private var hoverTrackingArea: NSTrackingArea?

    init(faqURL: URL, toolTip: String, accessibilityTitle: String) {
        self.faqURL = faqURL
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        if let symbol = NSImage(
            systemSymbolName: "questionmark.circle",
            accessibilityDescription: "\(accessibilityTitle) のヘルプ"
        )?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) {
            image = symbol
            imagePosition = .imageOnly
        } else {
            title = "?"
            font = .systemFont(ofSize: 12, weight: .medium)
        }
        contentTintColor = .secondaryLabelColor
        self.toolTip = toolTip
        setAccessibilityLabel("\(accessibilityTitle) のヘルプ")
        setAccessibilityHelp("クリックするとホームページの FAQ の該当箇所をブラウザで開きます")
        target = self
        action = #selector(openFAQ(_:))
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        contentTintColor = .controlAccentColor
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        contentTintColor = .secondaryLabelColor
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func openFAQ(_ sender: Any?) {
        contentTintColor = .secondaryLabelColor
        NSWorkspace.shared.open(faqURL)
    }
}

private final class TyperetSubtleActionButton: NSButton {
    private var hoverTrackingArea: NSTrackingArea?
    private let hoverTintColor: NSColor

    init(
        title: String,
        hoverTintColor: NSColor = .systemRed,
        toolTip: String,
        accessibilityLabel: String
    ) {
        self.hoverTintColor = hoverTintColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        font = .systemFont(ofSize: 11.5)
        contentTintColor = .secondaryLabelColor
        self.toolTip = toolTip
        setAccessibilityLabel(accessibilityLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if isEnabled {
            contentTintColor = hoverTintColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        contentTintColor = .secondaryLabelColor
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

@MainActor
final class TyperetSettingsWindowController: NSWindowController,
    NSWindowDelegate,
    NSTabViewDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSSearchFieldDelegate {

    static let shared = TyperetSettingsWindowController()

    enum Tab: String {
        case general = "general"
        case userDictionary = "user_dictionary"
    }

    private enum FAQTopic: String {
        case context = "setting-context"
        case screenTerms = "setting-screen-terms"
        case prewarm = "setting-prewarm"
        case autoChunk = "setting-auto-chunk"
        case autoDictionary = "setting-auto-dictionary"
        case userDictionary = "user-dictionary"
        case accessibilityPermission = "accessibility-permission"

        var url: URL {
            URL(string: "https://typeret.app/faq/#\(rawValue)")!
        }
    }

    private static let enabledColumnID = NSUserInterfaceItemIdentifier("enabled")
    private static let readingColumnID = NSUserInterfaceItemIdentifier("reading")
    private static let surfaceColumnID = NSUserInterfaceItemIdentifier("surface")
    private static let sourceColumnID = NSUserInterfaceItemIdentifier("source")
    private static let defaultDictionaryHint = "かな（カタカナ自動変換）または英数字と - . _ + # を登録できます。変更は即時反映されます。"

    private let tabView = NSTabView()

    // MARK: - General tab controls
    private let contextCheckbox = NSButton(checkboxWithTitle: "コンテキスト取得", target: nil, action: nil)
    private let screenTermsCheckbox = NSButton(checkboxWithTitle: "画面語彙の自動抽出 (Terms:)", target: nil, action: nil)
    private let accessibilityStatusLabel = NSTextField(labelWithString: "")
    private let openAccessibilitySettingsButton = NSButton(title: "アクセシビリティ設定を開く…", target: nil, action: nil)
    private let revealAppButton = NSButton(title: "アプリを表示", target: nil, action: nil)
    private let accessibilityHelpButton = TyperetHelpButton(
        faqURL: FAQTopic.accessibilityPermission.url,
        toolTip: "許可したのに未許可のままになる場合や更新後の再設定手順を確認します\nクリックで FAQ を開く",
        accessibilityTitle: "アクセシビリティ権限"
    )
    private let accessibilityStatusStack = NSStackView()
    private let screenTermsDebugLogCheckbox = NSButton(
        checkboxWithTitle: "抽出・送信した Terms をログへ記録（デバッグ用・平文保存）",
        target: nil,
        action: nil
    )
    private let screenTermsDebugLogStack = NSStackView()
    private let prewarmCheckbox = NSButton(checkboxWithTitle: "コンテキスト先読み (Prewarm)", target: nil, action: nil)
    private let autoChunkCheckbox = NSButton(checkboxWithTitle: "長文を自動分割変換（境界判定のみローカル）", target: nil, action: nil)
    private let autoDictionaryCheckbox = NSButton(checkboxWithTitle: "未知の英字固有語を検出して辞書登録を提案", target: nil, action: nil)
    private let autoUpdateCheckCheckbox = NSButton(checkboxWithTitle: "アップデートを自動で確認", target: nil, action: nil)
    private let updateVersionLabel = NSTextField(labelWithString: "")
    private let updateStatusLabel = NSTextField(labelWithString: "")
    private let updateActionButton = NSButton(title: "アップデートを確認", target: nil, action: nil)
    private let updateReleaseNotesButton = NSButton(title: "リリースノート", target: nil, action: nil)
    private let updateSkipButton = NSButton(title: "スキップ", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: "キャンセル", target: nil, action: nil)
    private let saveButton = NSButton(title: "保存", target: nil, action: nil)
    private let uninstallButton = TyperetSubtleActionButton(
        title: "アンインストール…",
        toolTip: "typeret をこの Mac からアンインストールします",
        accessibilityLabel: "typeret をアンインストール"
    )
    private var isUninstalling = false
    private var dictionaryObserver: NSObjectProtocol?
    private var suggestionsObserver: NSObjectProtocol?
    private var updateStateObserver: NSObjectProtocol?
    private var windowKeyObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?

    // MARK: - User dictionary tab controls
    private let dictionaryStore = TyperetUserDictionaryStore.shared
    private var dictionary = TyperetUserDictionary()
    private var filteredEntries: [TyperetUserDictionaryEntry] = []
    private var pendingSuggestions: [TyperetAutoDictionarySuggestion] = []
    private var editingEntryID: String?

    private let suggestionsBox = NSBox()
    private let suggestionsTitleLabel = NSTextField(labelWithString: "")
    private let suggestionsListStack = NSStackView()
    private let approveAllSuggestionsButton = NSButton(title: "すべて登録", target: nil, action: nil)
    private let readingField = NSTextField()
    private let surfaceField = NSTextField()
    private let submitEntryButton = NSButton(title: "追加", target: nil, action: nil)
    private let cancelEditButton = NSButton(title: "キャンセル", target: nil, action: nil)
    private let searchField = NSSearchField()
    private let dictCountLabel = NSTextField(labelWithString: "")
    private let importTSVButton = NSButton(title: "TSV インポート…", target: nil, action: nil)
    private let dictTableView = NSTableView()
    private let editEntryButton = NSButton(title: "編集", target: nil, action: nil)
    private let deleteEntryButton = NSButton(title: "削除", target: nil, action: nil)
    private let dictFeedbackLabel = NSTextField(labelWithString: "")

    init() {
        let window = TyperetSettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 570),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "typeret 設定"
        window.minSize = NSSize(width: 580, height: 530)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        buildContent()
        reload()

        dictionaryObserver = NotificationCenter.default.addObserver(
            forName: TyperetUserDictionaryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadDictionary(clearFeedback: false)
            }
        }
        suggestionsObserver = NotificationCenter.default.addObserver(
            forName: TyperetAutoDictionaryCoordinator.suggestionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadPendingSuggestions()
            }
        }
        updateStateObserver = NotificationCenter.default.addObserver(
            forName: TyperetUpdateController.stateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshUpdateControls()
            }
        }
        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateScreenTermsControls()
                self?.refreshUpdateControls()
            }
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateScreenTermsControls()
                self?.refreshUpdateControls()
            }
        }
    }

    deinit {
        if let dictionaryObserver {
            NotificationCenter.default.removeObserver(dictionaryObserver)
        }
        if let suggestionsObserver {
            NotificationCenter.default.removeObserver(suggestionsObserver)
        }
        if let updateStateObserver {
            NotificationCenter.default.removeObserver(updateStateObserver)
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        showWindow(sender, selecting: .general)
    }

    func showWindow(_ sender: Any?, selecting tab: Tab) {
        reload()
        selectTab(tab)
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func selectTab(_ tab: Tab) {
        tabView.selectTabViewItem(withIdentifier: tab.rawValue)
        updateDefaultKeyEquivalent(for: tab)
        if tab == .userDictionary {
            reloadDictionary(clearFeedback: false)
        }
    }

    private func updateDefaultKeyEquivalent(for tab: Tab) {
        saveButton.keyEquivalent = tab == .general ? "\r" : ""
    }

    private func buildContent() {
        guard let contentView = window?.contentView else {
            return
        }

        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.delegate = self

        let generalItem = NSTabViewItem(identifier: Tab.general.rawValue)
        generalItem.label = "一般"
        generalItem.view = buildGeneralTabView()
        tabView.addTabViewItem(generalItem)

        let dictionaryItem = NSTabViewItem(identifier: Tab.userDictionary.rawValue)
        dictionaryItem.label = "ユーザー辞書"
        dictionaryItem.view = buildUserDictionaryTabView()
        tabView.addTabViewItem(dictionaryItem)

        contentView.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            tabView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            tabView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            tabView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14)
        ])
    }

    private func buildGeneralTabView() -> NSView {
        let container = NSView()

        let contextTooltip = "変換時にアプリ名やカーソル前後の文章を文脈として渡し、変換精度を上げます（パスワード欄などでは自動停止）"
        contextCheckbox.target = self
        contextCheckbox.action = #selector(contextToggled(_:))
        contextCheckbox.toolTip = contextTooltip
        let contextRow = makeHelpRow(
            control: contextCheckbox,
            topic: .context,
            tooltip: contextTooltip,
            accessibilityTitle: "コンテキスト取得"
        )

        let screenTermsTooltip = "表示中のアクティブペインから固有名詞・技術語をバックグラウンド抽出し、変換ヒント (Terms:) として使います（アクセシビリティ権限が必要）"
        screenTermsCheckbox.target = self
        screenTermsCheckbox.action = #selector(screenTermsToggled(_:))
        screenTermsCheckbox.toolTip = screenTermsTooltip
        let screenTermsRow = makeHelpRow(
            control: screenTermsCheckbox,
            topic: .screenTerms,
            tooltip: screenTermsTooltip,
            accessibilityTitle: "画面語彙の自動抽出"
        )

        accessibilityStatusLabel.font = .systemFont(ofSize: 11.5)
        accessibilityStatusLabel.lineBreakMode = .byTruncatingTail
        accessibilityStatusLabel.maximumNumberOfLines = 1
        accessibilityStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        openAccessibilitySettingsButton.target = self
        openAccessibilitySettingsButton.action = #selector(openAccessibilitySettings(_:))
        openAccessibilitySettingsButton.bezelStyle = .rounded
        openAccessibilitySettingsButton.controlSize = .small

        revealAppButton.target = self
        revealAppButton.action = #selector(revealInstalledApp(_:))
        revealAppButton.bezelStyle = .rounded
        revealAppButton.controlSize = .small
        revealAppButton.toolTip = "TyperetInputMethod.app を Finder で表示します（アクセシビリティ設定への追加用）"

        let indentSpacer = NSView()
        indentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        accessibilityStatusStack.setViews(
            [indentSpacer, accessibilityStatusLabel, openAccessibilitySettingsButton, revealAppButton, accessibilityHelpButton],
            in: .leading
        )
        accessibilityStatusStack.orientation = .horizontal
        accessibilityStatusStack.alignment = .centerY
        accessibilityStatusStack.spacing = 6

        #if DEBUG || TYPERET_DEV_BUILD
        screenTermsDebugLogCheckbox.controlSize = .small
        screenTermsDebugLogCheckbox.font = .systemFont(ofSize: 11.5)
        screenTermsDebugLogCheckbox.toolTip = "有効にすると、抽出・送信した screen_terms の平文配列を ~/Library/Logs/typeret/events.jsonl に記録します（既定オフ）"
        let debugIndentSpacer = NSView()
        debugIndentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        screenTermsDebugLogStack.setViews([debugIndentSpacer, screenTermsDebugLogCheckbox], in: .leading)
        screenTermsDebugLogStack.orientation = .horizontal
        screenTermsDebugLogStack.alignment = .centerY
        screenTermsDebugLogStack.spacing = 8
        #else
        screenTermsDebugLogStack.isHidden = true
        #endif

        let screenTermsGroup = NSStackView(views: [
            screenTermsRow,
            accessibilityStatusStack,
            screenTermsDebugLogStack
        ])
        screenTermsGroup.orientation = .vertical
        screenTermsGroup.alignment = .leading
        screenTermsGroup.spacing = 4

        let prewarmTooltip = "入力開始時に文脈だけを先に送ってサーバー側を準備し、Enter 後の待ち時間を短縮します（入力文字列や辞書は送りません）"
        prewarmCheckbox.toolTip = prewarmTooltip
        let prewarmRow = makeHelpRow(
            control: prewarmCheckbox,
            topic: .prewarm,
            tooltip: prewarmTooltip,
            accessibilityTitle: "コンテキスト先読み"
        )

        let autoChunkTooltip = "長い入力の切れ目を端末内のモデルで判定し、前半を Enter 前に自動でクラウド変換・確定します"
        autoChunkCheckbox.toolTip = autoChunkTooltip
        let autoChunkRow = makeHelpRow(
            control: autoChunkCheckbox,
            topic: .autoChunk,
            tooltip: autoChunkTooltip,
            accessibilityTitle: "長文を自動分割変換"
        )

        let autoDictionaryTooltip = "繰り返し現れる辞書外の英字固有語を端末内で検出し、承認した語だけをユーザー辞書へ登録できます"
        autoDictionaryCheckbox.toolTip = autoDictionaryTooltip
        let autoDictionaryRow = makeHelpRow(
            control: autoDictionaryCheckbox,
            topic: .autoDictionary,
            tooltip: autoDictionaryTooltip,
            accessibilityTitle: "未知の英字固有語の自動辞書提案"
        )

        autoUpdateCheckCheckbox.toolTip = "バックグラウンドで 1 日 1 回新しいバージョンを確認します（ダウンロードとインストールは承認後に実行します）"

        updateVersionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        updateVersionLabel.textColor = .labelColor

        updateStatusLabel.font = .systemFont(ofSize: 11.5)
        updateStatusLabel.textColor = .secondaryLabelColor
        updateStatusLabel.lineBreakMode = .byTruncatingTail
        updateStatusLabel.maximumNumberOfLines = 2
        updateStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        updateActionButton.target = self
        updateActionButton.action = #selector(handleUpdateAction(_:))
        updateActionButton.bezelStyle = .rounded
        updateActionButton.controlSize = .small

        updateReleaseNotesButton.target = self
        updateReleaseNotesButton.action = #selector(openUpdateReleaseNotes(_:))
        updateReleaseNotesButton.isBordered = false
        updateReleaseNotesButton.font = .systemFont(ofSize: 11.5)
        updateReleaseNotesButton.contentTintColor = .linkColor
        updateReleaseNotesButton.isHidden = true

        updateSkipButton.target = self
        updateSkipButton.action = #selector(skipAvailableUpdate(_:))
        updateSkipButton.isBordered = false
        updateSkipButton.font = .systemFont(ofSize: 11.5)
        updateSkipButton.contentTintColor = .secondaryLabelColor
        updateSkipButton.isHidden = true

        let updateIndentSpacer = NSView()
        updateIndentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let updateActionSpacer = NSView()
        let updateControlsRow = NSStackView(views: [
            updateIndentSpacer,
            updateVersionLabel,
            updateActionButton,
            updateReleaseNotesButton,
            updateSkipButton,
            updateActionSpacer
        ])
        updateControlsRow.orientation = .horizontal
        updateControlsRow.alignment = .centerY
        updateControlsRow.spacing = 8

        let updateStatusIndentSpacer = NSView()
        updateStatusIndentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let updateStatusRow = NSStackView(views: [updateStatusIndentSpacer, updateStatusLabel])
        updateStatusRow.orientation = .horizontal
        updateStatusRow.alignment = .top
        updateStatusRow.spacing = 6

        let updateGroup = NSStackView(views: [
            autoUpdateCheckCheckbox,
            updateControlsRow,
            updateStatusRow
        ])
        updateGroup.orientation = .vertical
        updateGroup.alignment = .leading
        updateGroup.spacing = 5

        let faqLinkButton = makeWebLinkButton(title: "FAQ", action: #selector(openFAQPage(_:)))
        let privacyLinkButton = makeWebLinkButton(title: "プライバシー", action: #selector(openPrivacyPage(_:)))
        let termsLinkButton = makeWebLinkButton(title: "利用規約", action: #selector(openTermsPage(_:)))
        let licensesLinkButton = makeWebLinkButton(title: "ライセンス", action: #selector(openLicensesPage(_:)))
        let linksSpacer = NSView()
        uninstallButton.target = self
        uninstallButton.action = #selector(confirmUninstall(_:))
        let legalLinksStack = NSStackView(views: [
            faqLinkButton,
            privacyLinkButton,
            termsLinkButton,
            licensesLinkButton,
            linksSpacer,
            uninstallButton
        ])
        legalLinksStack.orientation = .horizontal
        legalLinksStack.alignment = .centerY
        legalLinksStack.spacing = 12

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle

        saveButton.target = self
        saveButton.action = #selector(save(_:))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.bezelStyle = .rounded

        let buttonStack = NSStackView(views: [cancelButton, saveButton])
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 8

        let spacer = NSView()
        let footerStack = NSStackView(views: [statusLabel, spacer, buttonStack])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 12

        let rootStack = NSStackView(views: [
            contextRow,
            screenTermsGroup,
            prewarmRow,
            autoChunkRow,
            autoDictionaryRow,
            updateGroup,
            legalLinksStack,
            footerStack
        ])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            accessibilityStatusStack.widthAnchor.constraint(lessThanOrEqualTo: rootStack.widthAnchor),
            updateGroup.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            updateControlsRow.widthAnchor.constraint(equalTo: updateGroup.widthAnchor),
            updateStatusRow.widthAnchor.constraint(equalTo: updateGroup.widthAnchor),
            legalLinksStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            linksSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12),
            footerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12)
        ])

        return container
    }

    private func buildUserDictionaryTabView() -> NSView {
        let container = NSView()

        // Add / Edit form row
        readingField.placeholderString = "読み (例: かじひろ / typeret / node.js)"
        readingField.target = self
        readingField.action = #selector(focusSurfaceField(_:))

        surfaceField.placeholderString = "単語 (例: 梶廣 / typeret / Node.js)"
        surfaceField.target = self
        surfaceField.action = #selector(submitDictionaryEntry(_:))

        submitEntryButton.target = self
        submitEntryButton.action = #selector(submitDictionaryEntry(_:))
        submitEntryButton.bezelStyle = .rounded

        cancelEditButton.target = self
        cancelEditButton.action = #selector(cancelDictionaryEdit(_:))
        cancelEditButton.bezelStyle = .rounded
        cancelEditButton.isHidden = true

        let formStack = NSStackView(views: [
            readingField,
            surfaceField,
            submitEntryButton,
            cancelEditButton
        ])
        formStack.orientation = .horizontal
        formStack.alignment = .centerY
        formStack.spacing = 8
        formStack.translatesAutoresizingMaskIntoConstraints = false

        // Search & import toolbar
        searchField.placeholderString = "読み・単語で検索"
        searchField.delegate = self
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true

        dictCountLabel.font = .systemFont(ofSize: 12)
        dictCountLabel.textColor = .secondaryLabelColor
        dictCountLabel.setContentHuggingPriority(.required, for: .horizontal)

        importTSVButton.target = self
        importTSVButton.action = #selector(importTSV(_:))
        importTSVButton.bezelStyle = .rounded
        importTSVButton.toolTip = "読み<TAB>単語 形式の TSV ファイルを取り込みます"

        let importTSVGroup = makeHelpRow(
            control: importTSVButton,
            topic: .userDictionary,
            tooltip: "ユーザー辞書の登録ルールと、読み<TAB>単語 形式の TSV 一括取り込み方法を確認します",
            accessibilityTitle: "ユーザー辞書・TSV インポート",
            spacing: 4
        )

        let toolbarStack = NSStackView(views: [searchField, dictCountLabel, importTSVGroup])
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 10
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false

        // Pending auto-dictionary suggestions banner (hidden when empty)
        suggestionsBox.boxType = .custom
        suggestionsBox.cornerRadius = 8
        suggestionsBox.borderWidth = 1
        suggestionsBox.borderColor = .separatorColor
        suggestionsBox.fillColor = NSColor.controlBackgroundColor
        suggestionsBox.isHidden = true
        suggestionsBox.translatesAutoresizingMaskIntoConstraints = false

        suggestionsTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        suggestionsTitleLabel.textColor = .labelColor

        approveAllSuggestionsButton.target = self
        approveAllSuggestionsButton.action = #selector(approveAllSuggestions(_:))
        approveAllSuggestionsButton.bezelStyle = .rounded
        approveAllSuggestionsButton.controlSize = .small

        let suggestionsHeaderSpacer = NSView()
        let suggestionsHeader = NSStackView(views: [
            suggestionsTitleLabel,
            suggestionsHeaderSpacer,
            approveAllSuggestionsButton
        ])
        suggestionsHeader.orientation = .horizontal
        suggestionsHeader.alignment = .centerY
        suggestionsHeader.spacing = 8

        suggestionsListStack.orientation = .vertical
        suggestionsListStack.alignment = .leading
        suggestionsListStack.spacing = 4

        let suggestionsContainer = NSStackView(views: [suggestionsHeader, suggestionsListStack])
        suggestionsContainer.orientation = .vertical
        suggestionsContainer.alignment = .leading
        suggestionsContainer.spacing = 6
        suggestionsContainer.translatesAutoresizingMaskIntoConstraints = false
        suggestionsBox.contentView = suggestionsContainer
        NSLayoutConstraint.activate([
            suggestionsContainer.leadingAnchor.constraint(equalTo: suggestionsBox.leadingAnchor, constant: 10),
            suggestionsContainer.trailingAnchor.constraint(equalTo: suggestionsBox.trailingAnchor, constant: -10),
            suggestionsContainer.topAnchor.constraint(equalTo: suggestionsBox.topAnchor, constant: 8),
            suggestionsContainer.bottomAnchor.constraint(equalTo: suggestionsBox.bottomAnchor, constant: -8),
            suggestionsHeader.widthAnchor.constraint(equalTo: suggestionsContainer.widthAnchor),
            suggestionsListStack.widthAnchor.constraint(equalTo: suggestionsContainer.widthAnchor),
            suggestionsHeaderSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
        ])

        // Table
        let enabledCol = NSTableColumn(identifier: Self.enabledColumnID)
        enabledCol.title = "有効"
        enabledCol.width = 48
        enabledCol.minWidth = 44
        enabledCol.maxWidth = 56

        let readingCol = NSTableColumn(identifier: Self.readingColumnID)
        readingCol.title = "読み"
        readingCol.width = 175
        readingCol.minWidth = 100

        let surfaceCol = NSTableColumn(identifier: Self.surfaceColumnID)
        surfaceCol.title = "単語"
        surfaceCol.width = 230
        surfaceCol.minWidth = 120

        let sourceCol = NSTableColumn(identifier: Self.sourceColumnID)
        sourceCol.title = "種別"
        sourceCol.width = 64
        sourceCol.minWidth = 54
        sourceCol.maxWidth = 80

        dictTableView.addTableColumn(enabledCol)
        dictTableView.addTableColumn(readingCol)
        dictTableView.addTableColumn(surfaceCol)
        dictTableView.addTableColumn(sourceCol)
        dictTableView.dataSource = self
        dictTableView.delegate = self
        dictTableView.usesAlternatingRowBackgroundColors = true
        dictTableView.allowsMultipleSelection = false
        dictTableView.allowsEmptySelection = true
        dictTableView.rowHeight = 24
        dictTableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        dictTableView.target = self
        dictTableView.doubleAction = #selector(editSelectedEntry(_:))

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = dictTableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        // Footer actions & feedback
        editEntryButton.target = self
        editEntryButton.action = #selector(editSelectedEntry(_:))
        editEntryButton.bezelStyle = .rounded
        editEntryButton.isEnabled = false

        deleteEntryButton.target = self
        deleteEntryButton.action = #selector(deleteSelectedEntry(_:))
        deleteEntryButton.bezelStyle = .rounded
        deleteEntryButton.isEnabled = false

        dictFeedbackLabel.font = .systemFont(ofSize: 12)
        dictFeedbackLabel.textColor = .secondaryLabelColor
        dictFeedbackLabel.lineBreakMode = .byTruncatingTail
        dictFeedbackLabel.maximumNumberOfLines = 2
        dictFeedbackLabel.stringValue = Self.defaultDictionaryHint

        let actionSpacer = NSView()
        let bottomStack = NSStackView(views: [editEntryButton, deleteEntryButton, actionSpacer, dictFeedbackLabel])
        bottomStack.orientation = .horizontal
        bottomStack.alignment = .centerY
        bottomStack.spacing = 8
        bottomStack.translatesAutoresizingMaskIntoConstraints = false

        let mainStack = NSStackView(views: [formStack, toolbarStack, suggestionsBox, scrollView, bottomStack])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            mainStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            mainStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            mainStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            formStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            toolbarStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            suggestionsBox.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            bottomStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            readingField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            surfaceField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            actionSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
        ])

        return container
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !isUninstalling
    }

    // MARK: - Uninstall flow

    @objc private func confirmUninstall(_ sender: Any?) {
        uninstallButton.contentTintColor = .secondaryLabelColor
        guard !isUninstalling else { return }

        let target = TyperetUninstaller.currentTarget()
        if case .unsupported(let bundleURL) = target {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "この場所からはアンインストールできません"
            alert.informativeText = "現在の typeret は通常のインストール先ではない場所から起動されています。\n\(bundleURL.path)"
            alert.addButton(withTitle: "閉じる")
            presentAlert(alert)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "typeret をアンインストールしますか？"
        switch target {
        case .system:
            alert.informativeText = "アプリ本体（/Library/Input Methods/TyperetInputMethod.app）とシステム登録情報を削除します。\n実行時に macOS の管理者パスワード（または Touch ID）の確認が表示されます。"
        case .userLocal:
            alert.informativeText = "アプリ本体（~/Library/Input Methods/TyperetInputMethod.app）と関連ファイルを削除します。"
        case .unsupported:
            return
        }

        let removeUserDataCheckbox = NSButton(
            checkboxWithTitle: "設定とユーザー辞書（~/.config/typeret）も削除する",
            target: nil,
            action: nil
        )
        removeUserDataCheckbox.state = .off
        removeUserDataCheckbox.font = .systemFont(ofSize: 12)
        removeUserDataCheckbox.sizeToFit()
        alert.accessoryView = removeUserDataCheckbox

        // First button is the default Return button so accidental Enter safely cancels.
        alert.addButton(withTitle: "キャンセル")
        let proceedButton = alert.addButton(withTitle: "アンインストール")
        if #available(macOS 11.0, *) {
            proceedButton.hasDestructiveAction = true
        }

        presentAlert(alert) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else {
                return
            }
            self.beginUninstall(target: target, removeUserData: removeUserDataCheckbox.state == .on)
        }
    }

    private func beginUninstall(target: TyperetUninstallTarget, removeUserData: Bool) {
        isUninstalling = true
        TyperetUninstaller.isUninstallInProgress = true
        setUninstallBusyUI(true)

        TyperetUninstaller.performUninstall(target: target, removeUserData: removeUserData) { [weak self] outcome in
            guard let self else {
                TyperetUninstaller.isUninstallInProgress = false
                return
            }
            switch outcome {
            case .cancelled:
                self.isUninstalling = false
                TyperetUninstaller.isUninstallInProgress = false
                self.setUninstallBusyUI(false)
                self.statusLabel.stringValue = ""

            case .failed(let message):
                self.isUninstalling = false
                TyperetUninstaller.isUninstallInProgress = false
                self.setUninstallBusyUI(false)
                self.statusLabel.stringValue = ""
                let errorAlert = NSAlert()
                errorAlert.alertStyle = .critical
                errorAlert.messageText = "アンインストールを完了できませんでした"
                errorAlert.informativeText = message
                errorAlert.addButton(withTitle: "閉じる")
                self.presentAlert(errorAlert)

            case .succeeded(_, let userDataStatus, let preservedSharedState, let warnings):
                let doneAlert = NSAlert()
                doneAlert.alertStyle = warnings.isEmpty ? .informational : .warning
                doneAlert.messageText = "typeret をアンインストールしました"
                var lines: [String] = []
                switch userDataStatus {
                case .removed:
                    lines.append("アプリ本体、設定、ユーザー辞書を削除しました。")
                case .notRequested:
                    lines.append("アプリ本体を削除しました（設定とユーザー辞書 ~/.config/typeret は保持されています）。")
                case .failed:
                    lines.append("アプリ本体を削除しましたが、設定とユーザー辞書（~/.config/typeret）は削除できず残っています。")
                }
                if preservedSharedState {
                    lines.append("別のインストール先に typeret が残っているため、共有の入力ソース設定とログは保持しました。")
                } else {
                    lines.append("システム設定の「入力ソース」や「アクセシビリティ」に項目が残っている場合は、一覧から削除してください。")
                }
                if !warnings.isEmpty {
                    lines.append("")
                    lines.append("一部の補助処理に警告があります:")
                    lines.append(contentsOf: warnings)
                }
                doneAlert.informativeText = lines.joined(separator: "\n")
                doneAlert.addButton(withTitle: "完了")
                self.presentAlert(doneAlert) { [weak self] _ in
                    self?.isUninstalling = false
                    TyperetUninstaller.isUninstallInProgress = false
                    self?.close()
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func setUninstallBusyUI(_ busy: Bool) {
        uninstallButton.isEnabled = !busy
        updateActionButton.isEnabled = !busy
        saveButton.isEnabled = !busy
        cancelButton.isEnabled = !busy
        if busy {
            statusLabel.stringValue = "アンインストールしています…"
            statusLabel.textColor = .secondaryLabelColor
        }
    }

    private func presentAlert(
        _ alert: NSAlert,
        completion: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                completion?(response)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            completion?(response)
        }
    }

    // MARK: - NSTabViewDelegate

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        guard let raw = tabViewItem?.identifier as? String,
              let tab = Tab(rawValue: raw)
        else {
            return
        }
        updateDefaultKeyEquivalent(for: tab)
        if tab == .userDictionary {
            reloadDictionary(clearFeedback: false)
        }
    }

    // MARK: - General tab logic

    @objc private func contextToggled(_ sender: Any?) {
        updateScreenTermsControls()
    }

    @objc private func screenTermsToggled(_ sender: Any?) {
        updateScreenTermsControls()
        if contextCheckbox.state == .on,
           screenTermsCheckbox.state == .on,
           !AXIsProcessTrusted() {
            openAccessibilitySettings(sender)
        }
    }

    @objc private func openAccessibilitySettings(_ sender: Any?) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func revealInstalledApp(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func makeHelpRow(
        control: NSView,
        topic: FAQTopic,
        tooltip: String,
        accessibilityTitle: String,
        spacing: CGFloat = 6
    ) -> NSStackView {
        let helpButton = TyperetHelpButton(
            faqURL: topic.url,
            toolTip: "\(tooltip)\nクリックで FAQ を開く",
            accessibilityTitle: accessibilityTitle
        )
        let row = NSStackView(views: [control, helpButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = spacing
        return row
    }

    private func makeWebLinkButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 11.5)
        button.contentTintColor = .linkColor
        return button
    }

    @objc private func openFAQPage(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/faq/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openPrivacyPage(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/privacy/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openTermsPage(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/terms/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openLicensesPage(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/licenses/") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateScreenTermsControls() {
        let contextOn = contextCheckbox.state == .on
        screenTermsCheckbox.isEnabled = contextOn
        let termsOn = contextOn && screenTermsCheckbox.state == .on
        guard termsOn else {
            accessibilityStatusStack.isHidden = true
            screenTermsDebugLogStack.isHidden = true
            return
        }
        accessibilityStatusStack.isHidden = false
        let showDebugLog = TyperetLogger.persistsLogsToDisk
        screenTermsDebugLogStack.isHidden = !showDebugLog
        screenTermsDebugLogCheckbox.isEnabled = showDebugLog
        let trusted = AXIsProcessTrusted()
        if trusted {
            accessibilityStatusLabel.stringValue = "アクセシビリティ権限: 許可済み"
            accessibilityStatusLabel.textColor = .systemGreen
            openAccessibilitySettingsButton.isHidden = true
            revealAppButton.isHidden = true
            accessibilityHelpButton.isHidden = true
        } else {
            accessibilityStatusLabel.stringValue = "アクセシビリティ権限が未許可です（TyperetInputMethod.app を許可してください）"
            accessibilityStatusLabel.textColor = .systemOrange
            openAccessibilitySettingsButton.isHidden = false
            revealAppButton.isHidden = false
            accessibilityHelpButton.isHidden = false
        }
    }

    private func reload() {
        let configuration = (try? TyperetFTConfiguration.load()) ?? TyperetFTConfiguration()
        contextCheckbox.state = configuration.contextEnabled ? .on : .off
        screenTermsCheckbox.state = configuration.screenTermsEnabled ? .on : .off
        screenTermsDebugLogCheckbox.state = configuration.screenTermsDebugLog ? .on : .off
        prewarmCheckbox.state = configuration.prewarmEnabled ? .on : .off
        autoChunkCheckbox.state = configuration.autoChunkEnabled ? .on : .off
        autoDictionaryCheckbox.state = configuration.autoDictionaryEnabled ? .on : .off
        autoUpdateCheckCheckbox.state = configuration.autoUpdateCheckEnabled ? .on : .off
        statusLabel.stringValue = ""
        updateScreenTermsControls()
        refreshUpdateControls()
        reloadDictionary(clearFeedback: true)
    }

    @objc private func handleUpdateAction(_ sender: Any?) {
        let updater = TyperetUpdateController.shared
        switch updater.state {
        case .downloading:
            updater.cancelDownload()
        case .available(let manifest):
            updater.downloadAndOpenInstaller(for: manifest)
        case .installerOpened(let manifest, let packageURL):
            updater.reopenInstallerOrRedownload(manifest: manifest, packageURL: packageURL)
        case .failed(_, let manifest?):
            updater.downloadAndOpenInstaller(for: manifest)
        case .idle, .upToDate, .unsupportedOS, .failed(_, nil):
            updater.checkForUpdates(manual: true)
        case .checking, .verifying:
            break
        }
    }

    @objc private func openUpdateReleaseNotes(_ sender: Any?) {
        guard let url = TyperetUpdateController.shared.availableManifest?.releaseNotesURL,
              TyperetUpdateDownloadPolicy.isAllowedReleaseNotesURL(url)
        else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func skipAvailableUpdate(_ sender: Any?) {
        guard let manifest = TyperetUpdateController.shared.availableManifest else { return }
        TyperetUpdateController.shared.skipUpdate(manifest)
    }

    private func refreshUpdateControls() {
        let updater = TyperetUpdateController.shared
        let current = updater.currentAppVersion
        updateVersionLabel.stringValue = "現在のバージョン: \(current.displayVersion)"
        updateActionButton.bezelColor = nil
        updateActionButton.isEnabled = !isUninstalling
        updateReleaseNotesButton.isHidden = true
        updateSkipButton.isHidden = true

        switch updater.state {
        case .idle:
            updateActionButton.title = "アップデートを確認"
            if updater.isDevelopmentBuild {
                updateStatusLabel.stringValue = "開発ビルドでは自動確認を行いません（手動確認は可能です）"
            } else {
                updateStatusLabel.stringValue = ""
            }
            updateStatusLabel.textColor = .secondaryLabelColor

        case .checking:
            updateActionButton.title = "確認中…"
            updateActionButton.isEnabled = false
            updateStatusLabel.stringValue = "最新バージョンを確認しています…"
            updateStatusLabel.textColor = .secondaryLabelColor

        case .upToDate:
            updateActionButton.title = "アップデートを確認"
            updateStatusLabel.stringValue = "最新バージョンです"
            updateStatusLabel.textColor = .systemGreen

        case .available(let manifest):
            updateActionButton.title = "v\(manifest.version) にアップデート…"
            updateActionButton.bezelColor = .controlAccentColor
            updateReleaseNotesButton.isHidden = manifest.releaseNotesURL == nil
            updateSkipButton.isHidden = false
            if let summary = manifest.singleLineReleaseNotesSummary {
                updateStatusLabel.stringValue = "v\(manifest.version) が利用可能です — \(summary)"
            } else {
                updateStatusLabel.stringValue = "v\(manifest.version) が利用可能です（署名検証後に標準インストーラを開きます）"
            }
            updateStatusLabel.textColor = .controlAccentColor

        case .downloading(let manifest, let progress):
            updateActionButton.title = "キャンセル"
            updateReleaseNotesButton.isHidden = manifest.releaseNotesURL == nil
            if let progress {
                let percent = Int((progress * 100.0).rounded())
                updateStatusLabel.stringValue = "v\(manifest.version) をダウンロード中… (\(percent)%)"
            } else {
                updateStatusLabel.stringValue = "v\(manifest.version) をダウンロード中…"
            }
            updateStatusLabel.textColor = .secondaryLabelColor

        case .verifying(let manifest):
            updateActionButton.title = "検証中…"
            updateActionButton.isEnabled = false
            updateReleaseNotesButton.isHidden = manifest.releaseNotesURL == nil
            updateStatusLabel.stringValue = "v\(manifest.version) の SHA-256・Developer ID 署名・公証を検証しています…"
            updateStatusLabel.textColor = .secondaryLabelColor

        case .installerOpened(let manifest, _):
            updateActionButton.title = "インストーラを再表示"
            updateReleaseNotesButton.isHidden = manifest.releaseNotesURL == nil
            updateStatusLabel.stringValue = "v\(manifest.version) のインストーラを開きました。画面の案内に従って完了してください。"
            updateStatusLabel.textColor = .systemGreen

        case .unsupportedOS(let manifest):
            updateActionButton.title = "アップデートを確認"
            updateStatusLabel.stringValue = "v\(manifest.version) は macOS \(manifest.minMacOS) 以降が必要です"
            updateStatusLabel.textColor = .systemOrange

        case .failed(let message, let manifest):
            if let manifest {
                updateActionButton.title = "v\(manifest.version) を再試行"
                updateReleaseNotesButton.isHidden = manifest.releaseNotesURL == nil
            } else {
                updateActionButton.title = "アップデートを確認"
            }
            updateStatusLabel.stringValue = message
            updateStatusLabel.textColor = .systemRed
        }
    }

    @objc private func save(_ sender: Any?) {
        guard !isUninstalling else { return }
        do {
            let configuration = TyperetFTConfiguration(
                contextEnabled: contextCheckbox.state == .on,
                screenTermsEnabled: screenTermsCheckbox.state == .on,
                screenTermsDebugLog: TyperetLogger.persistsLogsToDisk && screenTermsDebugLogCheckbox.state == .on,
                prewarmEnabled: prewarmCheckbox.state == .on,
                autoChunkEnabled: autoChunkCheckbox.state == .on,
                autoDictionaryEnabled: autoDictionaryCheckbox.state == .on,
                autoUpdateCheckEnabled: autoUpdateCheckCheckbox.state == .on
            )
            try configuration.save()
            TyperetLogger.shared.logScreenTerms = configuration.screenTermsEnabled && configuration.screenTermsDebugLog
            NotificationCenter.default.post(
                name: TyperetFTConfiguration.didChangeNotification,
                object: self
            )
            statusLabel.stringValue = ""
            close()
        } catch {
            statusLabel.stringValue = error.localizedDescription
            statusLabel.textColor = .systemRed
        }
    }

    @objc private func cancel(_ sender: Any?) {
        guard !isUninstalling else { return }
        close()
    }

    // MARK: - User dictionary tab logic

    private func reloadDictionary(clearFeedback: Bool) {
        dictionary = dictionaryStore.currentDictionary()
        if let editingID = editingEntryID,
           !dictionary.entries.contains(where: { $0.id == editingID }) {
            resetDictionaryForm()
        }
        applyDictionaryFilter()
        reloadPendingSuggestions()
        if clearFeedback {
            setDictionaryFeedback(Self.defaultDictionaryHint, color: .secondaryLabelColor)
        }
    }

    private func reloadPendingSuggestions() {
        pendingSuggestions = TyperetAutoDictionaryCoordinator.shared.pendingSuggestions()
        for view in suggestionsListStack.arrangedSubviews {
            suggestionsListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !pendingSuggestions.isEmpty else {
            suggestionsBox.isHidden = true
            return
        }
        suggestionsBox.isHidden = false
        suggestionsTitleLabel.stringValue = "自動検出された登録候補（\(pendingSuggestions.count) 件）"
        for (index, suggestion) in pendingSuggestions.prefix(5).enumerated() {
            let labelText = suggestion.reading == suggestion.surface
                ? suggestion.surface
                : "\(suggestion.surface)（読み: \(suggestion.reading)）"
            let label = NSTextField(labelWithString: labelText)
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingMiddle

            let approveBtn = NSButton(title: "登録", target: self, action: #selector(approveSingleSuggestion(_:)))
            approveBtn.bezelStyle = .rounded
            approveBtn.controlSize = .small
            approveBtn.tag = index

            let ignoreBtn = NSButton(title: "無視", target: self, action: #selector(ignoreSingleSuggestion(_:)))
            ignoreBtn.bezelStyle = .rounded
            ignoreBtn.controlSize = .small
            ignoreBtn.tag = index

            let spacer = NSView()
            let row = NSStackView(views: [label, spacer, approveBtn, ignoreBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            suggestionsListStack.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: suggestionsListStack.widthAnchor),
                spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
            ])
        }
        if pendingSuggestions.count > 5 {
            let moreLabel = NSTextField(labelWithString: "ほか \(pendingSuggestions.count - 5) 件…")
            moreLabel.font = .systemFont(ofSize: 11)
            moreLabel.textColor = .secondaryLabelColor
            suggestionsListStack.addArrangedSubview(moreLabel)
        }
    }

    @objc private func approveSingleSuggestion(_ sender: NSButton) {
        guard pendingSuggestions.indices.contains(sender.tag) else { return }
        let suggestion = pendingSuggestions[sender.tag]
        do {
            _ = try TyperetAutoDictionaryCoordinator.shared.approve(reading: suggestion.reading)
            setDictionaryFeedback("「\(suggestion.surface)」を登録しました", color: .systemGreen)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
        }
    }

    @objc private func ignoreSingleSuggestion(_ sender: NSButton) {
        guard pendingSuggestions.indices.contains(sender.tag) else { return }
        let suggestion = pendingSuggestions[sender.tag]
        do {
            try TyperetAutoDictionaryCoordinator.shared.ignore(reading: suggestion.reading)
            setDictionaryFeedback("「\(suggestion.surface)」を候補から除外しました", color: .secondaryLabelColor)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
        }
    }

    @objc private func approveAllSuggestions(_ sender: Any?) {
        do {
            let count = try TyperetAutoDictionaryCoordinator.shared.approveAll()
            setDictionaryFeedback("\(count) 件の候補を登録しました", color: .systemGreen)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
        }
    }

    private func applyDictionaryFilter() {
        let query = searchField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if query.isEmpty {
            filteredEntries = dictionary.entries
        } else {
            filteredEntries = dictionary.entries.filter { entry in
                entry.reading.lowercased().contains(query)
                    || entry.surface.lowercased().contains(query)
            }
        }
        let totalCount = dictionary.entries.count
        let enabledCount = dictionary.enabledEntries.count
        if query.isEmpty {
            dictCountLabel.stringValue = "全 \(totalCount) 件（有効 \(enabledCount) 件）"
        } else {
            dictCountLabel.stringValue = "\(filteredEntries.count) / \(totalCount) 件"
        }
        dictTableView.reloadData()
        updateDictionarySelectionButtons()
    }

    private func updateDictionarySelectionButtons() {
        let hasSelection = selectedFilteredEntry() != nil
        editEntryButton.isEnabled = hasSelection
        deleteEntryButton.isEnabled = hasSelection
    }

    private func selectedFilteredEntry() -> TyperetUserDictionaryEntry? {
        let row = dictTableView.selectedRow
        guard filteredEntries.indices.contains(row) else {
            return nil
        }
        return filteredEntries[row]
    }

    private func resetDictionaryForm() {
        editingEntryID = nil
        readingField.stringValue = ""
        surfaceField.stringValue = ""
        submitEntryButton.title = "追加"
        cancelEditButton.isHidden = true
    }

    private func setDictionaryFeedback(_ message: String, color: NSColor) {
        dictFeedbackLabel.stringValue = message
        dictFeedbackLabel.textColor = color
    }

    private func mutateDictionary<T>(
        _ transform: (inout TyperetUserDictionary) throws -> T
    ) throws -> T {
        let outcome = try dictionaryStore.mutate(transform)
        dictionary = outcome.dictionary
        TyperetAutoDictionaryCoordinator.shared.syncWithCurrentDictionary()
        applyDictionaryFilter()
        NotificationCenter.default.post(
            name: TyperetUserDictionaryStore.didChangeNotification,
            object: self
        )
        return outcome.result
    }

    @objc private func focusSurfaceField(_ sender: Any?) {
        window?.makeFirstResponder(surfaceField)
    }

    @objc private func submitDictionaryEntry(_ sender: Any?) {
        let rawReading = readingField.stringValue
        let rawSurface = surfaceField.stringValue
        do {
            if let editingID = editingEntryID {
                _ = try mutateDictionary { updated in
                    let existingEnabled = updated.entries.first(where: { $0.id == editingID })?.enabled ?? true
                    _ = try updated.updateEntry(
                        id: editingID,
                        reading: rawReading,
                        surface: rawSurface,
                        enabled: existingEnabled,
                        source: .manual
                    )
                }
                resetDictionaryForm()
                setDictionaryFeedback("エントリを更新しました", color: .systemGreen)
            } else {
                _ = try mutateDictionary { updated in
                    _ = try updated.addEntry(
                        reading: rawReading,
                        surface: rawSurface,
                        enabled: true,
                        source: .manual
                    )
                }
                resetDictionaryForm()
                setDictionaryFeedback("エントリを追加しました", color: .systemGreen)
            }
            window?.makeFirstResponder(readingField)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
        }
    }

    @objc private func cancelDictionaryEdit(_ sender: Any?) {
        resetDictionaryForm()
        setDictionaryFeedback(Self.defaultDictionaryHint, color: .secondaryLabelColor)
    }

    @objc private func editSelectedEntry(_ sender: Any?) {
        guard let entry = selectedFilteredEntry() else {
            return
        }
        editingEntryID = entry.id
        readingField.stringValue = entry.reading
        surfaceField.stringValue = entry.surface
        submitEntryButton.title = "更新"
        cancelEditButton.isHidden = false
        setDictionaryFeedback("選択したエントリを編集中です", color: .secondaryLabelColor)
        window?.makeFirstResponder(readingField)
    }

    @objc private func deleteSelectedEntry(_ sender: Any?) {
        guard let entry = selectedFilteredEntry() else {
            return
        }
        do {
            _ = try mutateDictionary { updated in
                _ = updated.removeEntry(id: entry.id)
            }
            if editingEntryID == entry.id {
                resetDictionaryForm()
            }
            setDictionaryFeedback("エントリを削除しました", color: .secondaryLabelColor)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
        }
    }

    @objc private func toggleEntryEnabled(_ sender: NSButton) {
        let row = dictTableView.row(for: sender)
        guard filteredEntries.indices.contains(row) else {
            return
        }
        let entry = filteredEntries[row]
        let isEnabled = sender.state == .on
        do {
            _ = try mutateDictionary { updated in
                _ = updated.setEnabled(id: entry.id, enabled: isEnabled)
            }
            setDictionaryFeedback(Self.defaultDictionaryHint, color: .secondaryLabelColor)
        } catch {
            setDictionaryFeedback(error.localizedDescription, color: .systemRed)
            dictTableView.reloadData()
        }
    }

    @objc private func importTSV(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "TSV ファイルをインポート"
        panel.message = "読み<TAB>単語 形式の TSV ファイルを選択してください"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.tabSeparatedText, .plainText]

        let handleSelection: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                return
            }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let result = try self.mutateDictionary { updated in
                    updated.importTSV(text)
                }
                self.setDictionaryFeedback(
                    "TSV インポート完了: \(result.addedCount) 件追加（重複 \(result.duplicateCount) 件、無効 \(result.skippedInvalidCount) 件）",
                    color: result.addedCount > 0 ? .systemGreen : .secondaryLabelColor
                )
            } catch {
                self.setDictionaryFeedback("TSV ファイルの読み込みに失敗しました", color: .systemRed)
            }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleSelection)
        } else {
            handleSelection(panel.runModal())
        }
    }

    // MARK: - NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as AnyObject? === searchField {
            applyDictionaryFilter()
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredEntries.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateDictionarySelectionButtons()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let columnID = tableColumn?.identifier,
              filteredEntries.indices.contains(row)
        else {
            return nil
        }
        let entry = filteredEntries[row]

        if columnID == Self.enabledColumnID {
            let cellID = NSUserInterfaceItemIdentifier("EnabledCheckboxCell")
            let cell: NSTableCellView
            let checkbox: NSButton
            if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView,
               let existing = reused.subviews.first as? NSButton {
                cell = reused
                checkbox = existing
            } else {
                cell = NSTableCellView()
                cell.identifier = cellID
                let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleEntryEnabled(_:)))
                button.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(button)
                NSLayoutConstraint.activate([
                    button.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                    button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
                checkbox = button
            }
            checkbox.state = entry.enabled ? .on : .off
            return cell
        }

        let cellID = NSUserInterfaceItemIdentifier("TextCell-\(columnID.rawValue)")
        let cell: NSTableCellView
        let textField: NSTextField
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView,
           let existing = reused.textField {
            cell = reused
            textField = existing
        } else {
            cell = NSTableCellView()
            cell.identifier = cellID
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            textField = label
        }

        if columnID == Self.readingColumnID {
            textField.stringValue = entry.reading
            textField.textColor = entry.enabled ? .labelColor : .tertiaryLabelColor
        } else if columnID == Self.surfaceColumnID {
            textField.stringValue = entry.surface
            textField.textColor = entry.enabled ? .labelColor : .tertiaryLabelColor
        } else {
            textField.stringValue = entry.source == .autoLearned ? "自動" : "手動"
            textField.textColor = entry.enabled ? .secondaryLabelColor : .tertiaryLabelColor
        }
        return cell
    }
}
