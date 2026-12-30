import AppKit
import ApplicationServices
import Carbon
import TyperetInputMethodCore

private final class TyperetOnboardingWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.contains(.command),
              let character = event.charactersIgnoringModifiers?.lowercased()
        else {
            return super.performKeyEquivalent(with: event)
        }
        switch character {
        case "w":
            performClose(nil)
            return true
        case "x":
            if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
        case "c":
            if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
        case "v":
            if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
        case "a":
            if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
        default:
            break
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Interactive drag source card representing `TyperetInputMethod.app` so users
/// can drag-and-drop it directly into System Settings → Accessibility without
/// ever opening Finder or hunting inside `/Library/Input Methods`.
private final class TyperetDraggableAppCardView: NSView, NSDraggingSource {
    private let bundleURL: URL
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "TyperetInputMethod.app")
    private let hintLabel = NSTextField(labelWithString: "ここをアクセシビリティ設定へドラッグ＆ドロップ")
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var isHovered = false {
        didSet { updateAppearance() }
    }
    private var isDraggingNow = false {
        didSet { updateAppearance() }
    }

    init(bundleURL: URL) {
        self.bundleURL = bundleURL
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        icon.size = NSSize(width: 34, height: 34)
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),
        ])

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle

        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleLabel, hintLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let grip = NSImageView()
        if let symbol = NSImage(
            systemSymbolName: "hand.draw",
            accessibilityDescription: "ドラッグ可能"
        )?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) {
            grip.image = symbol
            grip.contentTintColor = .secondaryLabelColor
        }
        grip.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        let row = NSStackView(views: [iconView, textStack, spacer, grip])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 6),
        ])

        toolTip = "このカードをシステム設定の「アクセシビリティ」一覧へドラッグ＆ドロップしてください"
        setAccessibilityRole(.button)
        setAccessibilityLabel("TyperetInputMethod.app（アクセシビリティ設定へドラッグ＆ドロップ）")
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        super.updateLayer()
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: isDraggingNow ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let current = convert(event.locationInWindow, from: nil)
        if let start = mouseDownPoint, hypot(current.x - start.x, current.y - start.y) < 3 {
            return
        }
        mouseDownPoint = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let dragIcon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        dragIcon.size = NSSize(width: 48, height: 48)
        let frame = NSRect(x: current.x - 24, y: current.y - 24, width: 48, height: 48)
        draggingItem.setDraggingFrame(frame, contents: dragIcon)

        isDraggingNow = true
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        isDraggingNow = false
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDraggingNow = false
        window?.invalidateCursorRects(for: self)
    }

    private func updateAppearance() {
        guard let layer else { return }
        layer.cornerRadius = 8
        layer.borderWidth = isHovered || isDraggingNow ? 1.5 : 1.0
        let accent = NSColor(srgbRed: 0.02, green: 0.59, blue: 0.41, alpha: 1.0)
        if isDraggingNow {
            layer.backgroundColor = accent.withAlphaComponent(0.16).cgColor
            layer.borderColor = accent.cgColor
        } else if isHovered {
            layer.backgroundColor = accent.withAlphaComponent(0.10).cgColor
            layer.borderColor = accent.withAlphaComponent(0.8).cgColor
        } else {
            layer.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Guided first-run setup window ("typeret を使い始める") inspired by modern
/// frictionless macOS IME onboarding:
///   1. Enable `typeret` input source (live status + one-click Keyboard Settings)
///   2. Optional Accessibility permission via direct drag-and-drop card
///   3. Live try-it-out text box right inside the window
@MainActor
final class TyperetOnboardingWindowController: NSWindowController, NSWindowDelegate {
    private static let accentColor = NSColor(srgbRed: 0.02, green: 0.59, blue: 0.41, alpha: 1.0)

    private let terminateOnClose: Bool
    private var pollTimer: Timer?
    private var tisEnabledObserver: NSObjectProtocol?
    private var tisSelectedObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?
    private var windowKeyObserver: NSObjectProtocol?
    private var isCheckingInputSource = false
    private var isInputSourceEnabled = false
    private var isAccessibilityGranted = false
    private var settingsWindowController: TyperetSettingsWindowController?

    private let step1Badge = NSTextField(labelWithString: "")
    private let step1Description = NSTextField(wrappingLabelWithString: "")
    private let openKeyboardButton = NSButton(title: "キーボード設定を開く…", target: nil, action: nil)

    private let step2Badge = NSTextField(labelWithString: "")
    private let step2Description = NSTextField(wrappingLabelWithString: "")
    private let openAccessibilityButton = NSButton(title: "アクセシビリティ設定を開く…", target: nil, action: nil)
    private let revealAppButton = NSButton(title: "Finder で表示", target: nil, action: nil)
    private let dragCard: TyperetDraggableAppCardView

    private let step3StatusLabel = NSTextField(labelWithString: "")
    private let testInputField = NSTextField()
    private let finishButton = NSButton(title: "完了して使い始める", target: nil, action: nil)

    init(terminateOnClose: Bool) {
        self.terminateOnClose = terminateOnClose
        self.dragCard = TyperetDraggableAppCardView(bundleURL: Bundle.main.bundleURL)

        let window = TyperetOnboardingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 604, height: 576),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "typeret を使い始める"
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        buildUI()
        refreshAllStates()
        startMonitoring()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pollTimer?.invalidate()
        if let tisEnabledObserver {
            DistributedNotificationCenter.default().removeObserver(tisEnabledObserver)
        }
        if let tisSelectedObserver {
            DistributedNotificationCenter.default().removeObserver(tisSelectedObserver)
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
        }
    }

    func showAndActivate() {
        refreshAllStates()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !TyperetUninstaller.isUninstallInProgress
    }

    func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        if let tisEnabledObserver {
            DistributedNotificationCenter.default().removeObserver(tisEnabledObserver)
            self.tisEnabledObserver = nil
        }
        if let tisSelectedObserver {
            DistributedNotificationCenter.default().removeObserver(tisSelectedObserver)
            self.tisSelectedObserver = nil
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
            self.windowKeyObserver = nil
        }
        if terminateOnClose && !TyperetUninstaller.isUninstallInProgress {
            NSApp.terminate(nil)
        }
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // Header
        let appIcon = NSImageView()
        let iconImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        iconImage.size = NSSize(width: 48, height: 48)
        appIcon.image = iconImage
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            appIcon.widthAnchor.constraint(equalToConstant: 48),
            appIcon.heightAnchor.constraint(equalToConstant: 48),
        ])

        let heading = NSTextField(labelWithString: "typeret を使い始める")
        heading.font = .systemFont(ofSize: 20, weight: .bold)

        let subtitle = NSTextField(labelWithString: "クリックとドラッグ＆ドロップだけで初期設定が完了します。")
        subtitle.font = .systemFont(ofSize: 12.5)
        subtitle.textColor = .secondaryLabelColor

        let titleStack = NSStackView(views: [heading, subtitle])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 3

        let headerStack = NSStackView(views: [appIcon, titleStack])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 12

        // Step 1 card: Input source
        openKeyboardButton.target = self
        openKeyboardButton.action = #selector(openKeyboardSettings(_:))
        openKeyboardButton.bezelStyle = .rounded

        step1Description.font = .systemFont(ofSize: 12)
        step1Description.textColor = .secondaryLabelColor
        step1Description.stringValue = "「キーボード設定を開く…」を押し、テキスト入力の「編集…」→ 左下の「＋」→「日本語」→「typeret 日本語」（英語環境は typeret Japanese）を追加し、確認ダイアログで「許可」を押してください。"

        let step1Body = NSStackView(views: [step1Description, openKeyboardButton])
        step1Body.orientation = .vertical
        step1Body.alignment = .leading
        step1Body.spacing = 8
        let step1Card = makeStepCard(
            number: "1",
            title: "入力ソースに typeret を追加（必須）",
            badge: step1Badge,
            body: step1Body
        )

        // Step 2 card: Accessibility drag-and-drop
        openAccessibilityButton.target = self
        openAccessibilityButton.action = #selector(openAccessibilitySettings(_:))
        openAccessibilityButton.bezelStyle = .rounded

        revealAppButton.target = self
        revealAppButton.action = #selector(revealAppInFinder(_:))
        revealAppButton.bezelStyle = .rounded
        revealAppButton.controlSize = .small

        step2Description.font = .systemFont(ofSize: 12)
        step2Description.textColor = .secondaryLabelColor
        step2Description.stringValue = "「アクセシビリティ設定を開く…」を押し、下の typeret カードを一覧へそのままドラッグ＆ドロップすると、カーソル前後の文章やアプリ情報を正確に取得して変換精度を高めます（画面語彙の自動抽出も詳細設定から有効化できます）。"

        let step2Buttons = NSStackView(views: [openAccessibilityButton, revealAppButton])
        step2Buttons.orientation = .horizontal
        step2Buttons.alignment = .centerY
        step2Buttons.spacing = 8

        let step2Body = NSStackView(views: [step2Description, step2Buttons, dragCard])
        step2Body.orientation = .vertical
        step2Body.alignment = .leading
        step2Body.spacing = 8
        NSLayoutConstraint.activate([
            dragCard.widthAnchor.constraint(equalTo: step2Body.widthAnchor),
        ])
        let step2Card = makeStepCard(
            number: "2",
            title: "アクセシビリティ権限を許可（推奨・ドラッグ＆ドロップ）",
            badge: step2Badge,
            body: step2Body
        )

        // Step 3 card: Try typing right here
        step3StatusLabel.font = .systemFont(ofSize: 12)
        step3StatusLabel.textColor = .secondaryLabelColor

        testInputField.placeholderString = "例: kyouha typeret wo tameshite imasu（打って Enter で一括変換！）"
        testInputField.font = .systemFont(ofSize: 13.5)
        testInputField.bezelStyle = .roundedBezel

        let typingHint = NSTextField(labelWithString: "英単語や記号も切り替えなしでそのまま打って Enter で変換できます（Space は半角スペース・単語候補は Tab）。")
        typingHint.font = .systemFont(ofSize: 11.5)
        typingHint.textColor = .tertiaryLabelColor
        typingHint.lineBreakMode = .byWordWrapping
        typingHint.maximumNumberOfLines = 2

        let step3Body = NSStackView(views: [step3StatusLabel, testInputField, typingHint])
        step3Body.orientation = .vertical
        step3Body.alignment = .leading
        step3Body.spacing = 7
        NSLayoutConstraint.activate([
            testInputField.widthAnchor.constraint(equalTo: step3Body.widthAnchor),
        ])
        let step3Card = makeStepCard(
            number: "3",
            title: "ここで試し打ちしてみる",
            badge: nil,
            body: step3Body
        )

        // Footer
        let openSettingsButton = NSButton(title: "詳細設定…", target: self, action: #selector(openSettings(_:)))
        openSettingsButton.bezelStyle = .rounded

        let faqButton = NSButton(title: "FAQ を開く", target: self, action: #selector(openFAQ(_:)))
        faqButton.isBordered = false
        faqButton.font = .systemFont(ofSize: 12)
        faqButton.contentTintColor = .linkColor

        finishButton.target = self
        finishButton.action = #selector(finish(_:))
        finishButton.bezelStyle = .rounded
        finishButton.controlSize = .large

        let footerSpacer = NSView()
        let footerStack = NSStackView(views: [openSettingsButton, faqButton, footerSpacer, finishButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 10

        let rootStack = NSStackView(views: [headerStack, step1Card, step2Card, step3Card, footerStack])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 22),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -16),
            step1Card.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            step2Card.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            step3Card.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footerSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8),
        ])
    }

    private func makeStepCard(
        number: String,
        title: String,
        badge: NSTextField?,
        body: NSView
    ) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = NSColor.controlBackgroundColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let circle = NSTextField(labelWithString: number)
        circle.alignment = .center
        circle.font = .systemFont(ofSize: 12, weight: .bold)
        circle.textColor = .white
        circle.wantsLayer = true
        circle.layer?.backgroundColor = Self.accentColor.cgColor
        circle.layer?.cornerRadius = 11
        circle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: 22),
            circle.heightAnchor.constraint(equalToConstant: 22),
        ])

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)

        let headerSpacer = NSView()
        var headerViews: [NSView] = [circle, titleLabel, headerSpacer]
        if let badge {
            badge.font = .systemFont(ofSize: 11.5, weight: .semibold)
            badge.setContentHuggingPriority(.required, for: .horizontal)
            headerViews.append(badge)
        }
        let headerRow = NSStackView(views: headerViews)
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let container = NSStackView(views: [headerRow, body])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false

        box.contentView = container
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            container.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            container.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            container.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: container.widthAnchor),
            body.widthAnchor.constraint(equalTo: container.widthAnchor),
            headerSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8),
        ])
        return box
    }

    // MARK: - Live status monitoring

    private func startMonitoring() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAccessibilityGranted = AXIsProcessTrusted()
                self.updateStepBadges()
                if !self.isInputSourceEnabled {
                    self.refreshInputSourceEnabledAsync()
                }
            }
        }
        tisEnabledObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllStates()
            }
        }
        tisSelectedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateCurrentInputSourceLabel()
            }
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllStates()
            }
        }
        if let window {
            windowKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAllStates()
                }
            }
        }
    }

    private func refreshAllStates() {
        isAccessibilityGranted = AXIsProcessTrusted()
        updateCurrentInputSourceLabel()
        updateStepBadges()
        refreshInputSourceEnabledAsync()
    }

    /// Queries enabled state in a fresh child process (`--check-input-source-enabled`)
    /// so macOS's in-process TIS cache never hides newly enabled third-party IMEs.
    private func refreshInputSourceEnabledAsync() {
        guard !isCheckingInputSource,
              let executableURL = Bundle.main.executableURL
        else {
            return
        }
        isCheckingInputSource = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proc = Process()
            proc.executableURL = executableURL
            proc.arguments = ["--check-input-source-enabled"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            var enabled = false
            do {
                try proc.run()
                proc.waitUntilExit()
                enabled = (proc.terminationStatus == 0)
            } catch {
                enabled = false
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingInputSource = false
                if self.isInputSourceEnabled != enabled {
                    self.isInputSourceEnabled = enabled
                    self.updateStepBadges()
                }
            }
        }
    }

    private func updateCurrentInputSourceLabel() {
        let currentID = currentKeyboardInputSourceID()
        if currentID == TyperetInputSourceRegistrarCore.japaneseInputSourceID {
            step3StatusLabel.stringValue = "✓ typeret が選択されています — 下の入力欄にそのまま打って Enter を押してみてください！"
            step3StatusLabel.textColor = .systemGreen
        } else if isInputSourceEnabled {
            step3StatusLabel.stringValue = "メニューバーの入力メニュー（または 🌐 / Control + Space）から typeret に切り替えてお試しください。"
            step3StatusLabel.textColor = .secondaryLabelColor
        } else {
            step3StatusLabel.stringValue = "ステップ 1 で入力ソースを追加したあと、メニューバーから typeret に切り替えてお試しください。"
            step3StatusLabel.textColor = .secondaryLabelColor
        }
    }

    private func updateStepBadges() {
        if isInputSourceEnabled {
            step1Badge.stringValue = "✓ 追加済み"
            step1Badge.textColor = .systemGreen
            openKeyboardButton.title = "キーボード設定を開く…"
        } else {
            step1Badge.stringValue = "未設定"
            step1Badge.textColor = .systemOrange
            openKeyboardButton.title = "キーボード設定を開く…"
        }

        if isAccessibilityGranted {
            step2Badge.stringValue = "✓ 許可済み"
            step2Badge.textColor = .systemGreen
            dragCard.isHidden = true
            openAccessibilityButton.isHidden = true
            revealAppButton.isHidden = true
            step2Description.stringValue = "アクセシビリティ権限は許可済みです。カーソル前後の文脈取得が利用できます（画面語彙の自動抽出も詳細設定から有効化できます）。"
        } else {
            step2Badge.stringValue = "任意・未許可"
            step2Badge.textColor = .secondaryLabelColor
            dragCard.isHidden = false
            openAccessibilityButton.isHidden = false
            revealAppButton.isHidden = false
            step2Description.stringValue = "「アクセシビリティ設定を開く…」を押し、下の typeret カードを一覧へそのままドラッグ＆ドロップすると、カーソル前後の文章やアプリ情報を正確に取得して変換精度を高めます（画面語彙の自動抽出も詳細設定から有効化できます）。"
        }

        finishButton.bezelColor = isInputSourceEnabled ? Self.accentColor : nil
        updateCurrentInputSourceLabel()
    }

    private func currentKeyboardInputSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    // MARK: - Actions

    @objc private func openKeyboardSettings(_ sender: Any?) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func openAccessibilitySettings(_ sender: Any?) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func revealAppInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    @objc private func openSettings(_ sender: Any?) {
        if settingsWindowController == nil {
            settingsWindowController = TyperetSettingsWindowController()
        }
        settingsWindowController?.showWindow(sender, selecting: .general)
    }

    @objc private func openFAQ(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/faq/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func finish(_ sender: Any?) {
        window?.close()
    }
}
