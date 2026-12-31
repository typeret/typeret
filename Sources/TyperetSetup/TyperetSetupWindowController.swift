import AppKit
import Carbon
import Foundation
import TyperetInputMethodCore

private final class TyperetSetupWindow: NSWindow {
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

/// Draggable app card carrying the enclosing `TyperetInputMethod.app` bundle URL
/// so users can drag directly into macOS Accessibility Settings without opening
/// Finder or hunting inside `/Library/Input Methods`.
private final class TyperetDraggableAppCardView: NSView, NSDraggingSource {
    private let bundleURL: URL
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var isHovered = false {
        didSet { updateAppearance() }
    }
    private var isDraggingNow = false {
        didSet {
            updateAppearance()
            window?.invalidateCursorRects(for: self)
        }
    }

    init(bundleURL: URL, subtitle: String) {
        self.bundleURL = bundleURL
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1.5
        setAccessibilityRole(.group)
        setAccessibilityLabel("TyperetInputMethod.app（\(subtitle)）")

        let iconView = NSImageView()
        let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        icon.size = NSSize(width: 36, height: 36)
        iconView.image = icon
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),
        ])

        let titleLabel = NSTextField(labelWithString: "TyperetInputMethod.app")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let subtitleLabel = NSTextField(labelWithString: subtitle)
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let gripImageView = NSImageView()
        if let symbol = NSImage(
            systemSymbolName: "hand.draw",
            accessibilityDescription: "ドラッグ可能"
        )?.withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) {
            gripImageView.image = symbol
            gripImageView.contentTintColor = .secondaryLabelColor
        }
        gripImageView.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        let row = NSStackView(views: [iconView, textStack, spacer, gripImageView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8),
        ])

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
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
        context == .outsideApplication ? [.copy, .link] : .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDraggingNow = false
    }

    private func updateAppearance() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isDraggingNow {
                layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
                layer.borderColor = NSColor.controlAccentColor.cgColor
            } else if isHovered {
                layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
                layer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            } else {
                layer.backgroundColor = NSColor.controlBackgroundColor.cgColor
                layer.borderColor = NSColor.separatorColor.cgColor
            }
        }
    }
}

/// Standalone setup window (`app.typeret.setup`) running in a distinct bundle
/// from `TyperetInputMethod.app` (`app.typeret.inputmethod.typeret`) so macOS
/// IMK can attach directly to Step 3's try-typing field without self-IPC blocking
/// or preventing `imklaunchagent` from launching the real IMK server.
@MainActor
final class TyperetSetupWindowController: NSWindowController, NSWindowDelegate {
    private static let accentColor = NSColor(srgbRed: 0.02, green: 0.59, blue: 0.41, alpha: 1.0)
    private static let supportsOneClickEnablePrompt =
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

    private let parentIMEBundleURL: URL
    private let parentIMEExecutableURL: URL
    private var pollTimer: Timer?
    private var tisEnabledObserver: NSObjectProtocol?
    private var tisSelectedObserver: NSObjectProtocol?
    private var imeStatusObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?
    private var windowKeyObserver: NSObjectProtocol?
    private var isCheckingInputSource = false
    private var isInputSourceEnabled = false
    private var isAccessibilityGranted = false
    private var conflictingIMEBundleURL: URL?
    private var hasAttemptedIMELaunch = false

    private let step1Badge = NSTextField(labelWithString: "")
    private let step1Description = NSTextField(wrappingLabelWithString: "")
    private let addInputSourceButton = NSButton(title: "typeret を入力ソースに追加…", target: nil, action: nil)
    private let openKeyboardButton = NSButton(title: "キーボード設定を開く…", target: nil, action: nil)

    private let step2Badge = NSTextField(labelWithString: "")
    private let step2Description = NSTextField(wrappingLabelWithString: "")
    private let openAccessibilityButton = NSButton(
        title: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            ? "権限設定を開く…"
            : "アクセシビリティ設定を開く…",
        target: nil,
        action: nil
    )
    private let copyPathButton = NSButton(title: "パスをコピー", target: nil, action: nil)
    private let revealAppButton = NSButton(title: "Finder で表示", target: nil, action: nil)
    private let dragCard: TyperetDraggableAppCardView
    private var copyResetWorkItem: DispatchWorkItem?

    private let step3StatusLabel = NSTextField(labelWithString: "")
    private let testInputField = NSTextField()
    private let settingsButton = NSButton(title: "詳細設定…", target: nil, action: nil)
    private let finishButton = NSButton(title: "完了して使い始める", target: nil, action: nil)

    init() {
        let resolvedParent = TyperetSetupIPC.resolveParentIMEBundleURL(
            setupBundleURL: Bundle.main.bundleURL
        )
        self.parentIMEBundleURL = resolvedParent
        self.parentIMEExecutableURL = resolvedParent
            .appendingPathComponent("Contents/MacOS/TyperetInputMethod", isDirectory: false)
        let cardSubtitle = Self.supportsOneClickEnablePrompt
            ? "「＋」で開いた選択画面へドラッグ＆ドロップ（または上の「パスをコピー」）"
            : "ここをアクセシビリティ設定へドラッグ＆ドロップ"
        self.dragCard = TyperetDraggableAppCardView(bundleURL: resolvedParent, subtitle: cardSubtitle)

        let window = TyperetSetupWindow(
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
        startMonitoring()
        ensureParentIMERunningIfSafe()
        refreshAllStates()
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
        if let imeStatusObserver {
            DistributedNotificationCenter.default().removeObserver(imeStatusObserver)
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
        if let imeStatusObserver {
            DistributedNotificationCenter.default().removeObserver(imeStatusObserver)
            self.imeStatusObserver = nil
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
            self.windowKeyObserver = nil
        }
        NSApp.terminate(nil)
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let appIcon = NSImageView()
        let iconImage = NSWorkspace.shared.icon(forFile: parentIMEBundleURL.path)
        iconImage.size = NSSize(width: 48, height: 48)
        appIcon.image = iconImage
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            appIcon.widthAnchor.constraint(equalToConstant: 48),
            appIcon.heightAnchor.constraint(equalToConstant: 48),
        ])

        let heading = NSTextField(labelWithString: "typeret を使い始める")
        heading.font = .systemFont(ofSize: 20, weight: .bold)

        let subtitle = NSTextField(
            labelWithString: Self.supportsOneClickEnablePrompt
                ? "案内に沿って数クリックで初期設定が完了します。"
                : "クリックとドラッグ＆ドロップだけで初期設定が完了します。"
        )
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
        addInputSourceButton.target = self
        addInputSourceButton.action = #selector(requestEnableInputSource(_:))
        addInputSourceButton.bezelStyle = .rounded

        openKeyboardButton.target = self
        openKeyboardButton.action = #selector(openKeyboardSettings(_:))
        openKeyboardButton.bezelStyle = .rounded

        step1Description.font = .systemFont(ofSize: 12)
        step1Description.textColor = .secondaryLabelColor
        if Self.supportsOneClickEnablePrompt {
            step1Description.stringValue = "「typeret を入力ソースに追加…」を押し、システム設定に表示される確認ダイアログで「許可」をクリックしてください。"
        } else {
            step1Description.stringValue = "「キーボード設定を開く…」を押し、テキスト入力の「編集…」→ 左下の「＋」→「日本語」→「typeret 日本語」（英語環境は typeret Japanese）を追加し、確認ダイアログで「許可」を押してください。"
        }

        let step1Buttons: NSStackView
        if Self.supportsOneClickEnablePrompt {
            addInputSourceButton.bezelColor = Self.accentColor
            step1Buttons = NSStackView(views: [addInputSourceButton, openKeyboardButton])
        } else {
            addInputSourceButton.isHidden = true
            step1Buttons = NSStackView(views: [openKeyboardButton])
        }
        step1Buttons.orientation = .horizontal
        step1Buttons.alignment = .centerY
        step1Buttons.spacing = 8

        let step1Body = NSStackView(views: [step1Description, step1Buttons])
        step1Body.orientation = .vertical
        step1Body.alignment = .leading
        step1Body.spacing = 8
        let step1Card = makeStepCard(
            number: "1",
            title: "入力ソースに typeret を追加（必須）",
            badge: step1Badge,
            body: step1Body
        )

        // Step 2 card: Accessibility permission
        openAccessibilityButton.target = self
        openAccessibilityButton.action = #selector(openAccessibilitySettings(_:))
        openAccessibilityButton.bezelStyle = .rounded

        copyPathButton.target = self
        copyPathButton.action = #selector(copyAppPath(_:))
        copyPathButton.bezelStyle = .rounded
        copyPathButton.toolTip = "TyperetInputMethod.app のパスをクリップボードへコピーします（選択画面で ⌘⇧G → ペースト）"

        revealAppButton.target = self
        revealAppButton.action = #selector(revealAppInFinder(_:))
        revealAppButton.bezelStyle = .rounded
        revealAppButton.toolTip = "Finder で TyperetInputMethod.app を選択表示します"

        step2Description.font = .systemFont(ofSize: 12)
        step2Description.textColor = .secondaryLabelColor
        step2Description.stringValue = "「アクセシビリティ設定を開く…」を押し、下の typeret カードを一覧へそのままドラッグ＆ドロップすると、カーソル前後の文章やアプリ情報を正確に取得して変換精度を高めます（画面語彙の自動抽出も詳細設定から有効化できます）。"

        let step2Buttons: NSStackView
        if Self.supportsOneClickEnablePrompt {
            step2Buttons = NSStackView(views: [openAccessibilityButton, copyPathButton, revealAppButton])
        } else {
            copyPathButton.isHidden = true
            step2Buttons = NSStackView(views: [openAccessibilityButton, revealAppButton])
        }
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
            title: Self.supportsOneClickEnablePrompt
                ? "アクセシビリティ権限を許可（任意）"
                : "アクセシビリティ権限を許可（推奨・ドラッグ＆ドロップ）",
            badge: step2Badge,
            body: step2Body
        )

        // Step 3 card: Try typing live
        step3StatusLabel.font = .systemFont(ofSize: 12)
        step3StatusLabel.textColor = .secondaryLabelColor

        testInputField.placeholderString = "例: kyouha typeret wo tameshite imasu（打って Enter で一括変換！）"
        testInputField.font = .systemFont(ofSize: 13.5)
        testInputField.bezelStyle = .roundedBezel
        testInputField.translatesAutoresizingMaskIntoConstraints = false

        let step3Hint = NSTextField(labelWithString: "英単語や記号も切り替えなしでそのまま打って Enter で変換できます（Space は半角スペース・単語候補は Tab）。")
        step3Hint.font = .systemFont(ofSize: 11)
        step3Hint.textColor = .tertiaryLabelColor

        let step3Body = NSStackView(views: [step3StatusLabel, testInputField, step3Hint])
        step3Body.orientation = .vertical
        step3Body.alignment = .leading
        step3Body.spacing = 6
        NSLayoutConstraint.activate([
            testInputField.widthAnchor.constraint(equalTo: step3Body.widthAnchor),
        ])
        let step3Card = makeStepCard(
            number: "3",
            title: "ここで試し打ちしてみる",
            badge: nil,
            body: step3Body
        )

        // Footer bar
        settingsButton.target = self
        settingsButton.action = #selector(openSettings(_:))
        settingsButton.bezelStyle = .rounded

        let faqButton = NSButton(title: "FAQ を開く", target: self, action: #selector(openFAQ(_:)))
        faqButton.isBordered = false
        faqButton.font = .systemFont(ofSize: 12)
        faqButton.contentTintColor = .linkColor

        finishButton.target = self
        finishButton.action = #selector(finishOnboarding(_:))
        finishButton.bezelStyle = .rounded
        finishButton.controlSize = .large

        let footerSpacer = NSView()
        let footerStack = NSStackView(views: [settingsButton, faqButton, footerSpacer, finishButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 12

        let rootStack = NSStackView(views: [
            headerStack,
            step1Card,
            step2Card,
            step3Card,
            footerStack,
        ])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -16),
            headerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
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
        body: NSStackView
    ) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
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
        titleLabel.textColor = .labelColor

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

    // MARK: - Live status monitoring & parent IME IPC

    private func detectConflictingIMEBundleURL() -> URL? {
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: TyperetInputSourceRegistrarCore.bundleID
        )
        if running.contains(where: { $0.bundleURL?.standardizedFileURL == parentIMEBundleURL }) {
            return nil
        }
        return running.first?.bundleURL?.standardizedFileURL
    }

    private func ensureParentIMERunningIfSafe(completion: ((_ launchedFresh: Bool) -> Void)? = nil) {
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: TyperetInputSourceRegistrarCore.bundleID
        )
        let matchingRunning = running.contains {
            $0.bundleURL?.standardizedFileURL == parentIMEBundleURL
        }
        if matchingRunning {
            conflictingIMEBundleURL = nil
            completion?(false)
            return
        }
        // Never launch the system bundle on top of an already-running developer
        // install (or vice versa) because both share the IMK connection name.
        if let conflictURL = running.first?.bundleURL?.standardizedFileURL {
            conflictingIMEBundleURL = conflictURL
            updateStepBadges()
            completion?(false)
            return
        }
        conflictingIMEBundleURL = nil
        guard FileManager.default.isExecutableFile(atPath: parentIMEExecutableURL.path) else {
            completion?(false)
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        hasAttemptedIMELaunch = true
        NSWorkspace.shared.openApplication(at: parentIMEBundleURL, configuration: config) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.requestParentIMEStatus()
                completion?(true)
            }
        }
    }

    private func startMonitoring() {
        let expectedBundlePath = parentIMEBundleURL.path
        imeStatusObserver = DistributedNotificationCenter.default().addObserver(
            forName: TyperetSetupIPC.statusResponseNotification,
            object: expectedBundlePath,
            queue: .main
        ) { [weak self] notification in
            let granted = (notification.userInfo?[TyperetSetupIPC.accessibilityGrantedUserInfoKey] as? Bool) ?? false
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isAccessibilityGranted != granted {
                    self.isAccessibilityGranted = granted
                    self.updateStepBadges()
                }
            }
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.requestParentIMEStatus()
                self.updateCurrentInputSourceLabel()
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
        requestParentIMEStatus()
        updateCurrentInputSourceLabel()
        updateStepBadges()
        refreshInputSourceEnabledAsync()
    }

    private func requestParentIMEStatus() {
        let conflict = detectConflictingIMEBundleURL()
        if conflictingIMEBundleURL != conflict {
            conflictingIMEBundleURL = conflict
            updateStepBadges()
        }
        guard conflict == nil else {
            return
        }
        if !hasAttemptedIMELaunch {
            ensureParentIMERunningIfSafe()
        }
        DistributedNotificationCenter.default().postNotificationName(
            TyperetSetupIPC.requestStatusNotification,
            object: parentIMEBundleURL.path,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    /// Queries enabled state in a fresh child process (`--check-input-source-enabled`)
    /// so macOS's in-process TIS cache never hides newly enabled third-party IMEs.
    private func refreshInputSourceEnabledAsync() {
        guard !isCheckingInputSource,
              FileManager.default.isExecutableFile(atPath: parentIMEExecutableURL.path)
        else {
            return
        }
        isCheckingInputSource = true
        let executableURL = parentIMEExecutableURL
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
                    if enabled {
                        self.ensureParentIMERunningIfSafe()
                    }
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
            addInputSourceButton.isHidden = true
            openKeyboardButton.title = "キーボード設定を開く…"
        } else {
            step1Badge.stringValue = "未設定"
            step1Badge.textColor = .systemOrange
            addInputSourceButton.isHidden = !Self.supportsOneClickEnablePrompt
            openKeyboardButton.title = Self.supportsOneClickEnablePrompt
                ? "手動でキーボード設定を開く…"
                : "キーボード設定を開く…"
        }

        if let conflictURL = conflictingIMEBundleURL {
            step2Badge.stringValue = "別環境が稼働中"
            step2Badge.textColor = .systemOrange
            dragCard.isHidden = false
            openAccessibilityButton.isHidden = false
            copyPathButton.isHidden = !Self.supportsOneClickEnablePrompt
            revealAppButton.isHidden = false
            step2Description.stringValue = "別の場所（\(conflictURL.path)）の typeret が起動中のため、この環境のアクセシビリティ許可状態の確認と「詳細設定…」は一時的に利用できません。"
            settingsButton.isEnabled = false
            settingsButton.toolTip = "別の場所の typeret が稼働中のため詳細設定を開けません"
        } else if isAccessibilityGranted {
            step2Badge.stringValue = "✓ 許可済み"
            step2Badge.textColor = .systemGreen
            dragCard.isHidden = true
            openAccessibilityButton.isHidden = true
            copyPathButton.isHidden = true
            revealAppButton.isHidden = true
            step2Description.stringValue = "アクセシビリティ権限は許可済みです。カーソル前後の文脈取得が利用できます（画面語彙の自動抽出も詳細設定から有効化できます）。"
            settingsButton.isEnabled = true
            settingsButton.toolTip = nil
        } else {
            step2Badge.stringValue = "任意・未許可"
            step2Badge.textColor = .secondaryLabelColor
            dragCard.isHidden = false
            openAccessibilityButton.isHidden = false
            copyPathButton.isHidden = !Self.supportsOneClickEnablePrompt
            revealAppButton.isHidden = false
            if Self.supportsOneClickEnablePrompt {
                step2Description.stringValue = "「権限設定を開く…」→ 左下の「＋」を押し、開いたファイル選択画面へ下の typeret カードをドラッグ＆ドロップ（または「パスをコピー」→ ⌘⇧G で貼り付け）して追加してください。カーソル前後の文脈取得がさらに正確になります（画面語彙の自動抽出も詳細設定から有効化できます）。"
            } else {
                step2Description.stringValue = "「アクセシビリティ設定を開く…」を押し、下の typeret カードを一覧へそのままドラッグ＆ドロップすると、カーソル前後の文章やアプリ情報を正確に取得して変換精度を高めます（画面語彙の自動抽出も詳細設定から有効化できます）。"
            }
            settingsButton.isEnabled = true
            settingsButton.toolTip = nil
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

    @objc private func requestEnableInputSource(_ sender: Any?) {
        let properties = [
            kTISPropertyInputSourceID as String: TyperetInputSourceRegistrarCore.japaneseInputSourceID as CFString
        ] as CFDictionary
        var source: TISInputSource?
        if let list = TISCreateInputSourceList(properties, true)?.takeRetainedValue() as? [TISInputSource] {
            source = list.first
        }
        if source == nil {
            _ = TISRegisterInputSource(parentIMEBundleURL as CFURL)
            if let list = TISCreateInputSourceList(properties, true)?.takeRetainedValue() as? [TISInputSource] {
                source = list.first
            }
        }
        if let source {
            _ = TISEnableInputSource(source)
        } else {
            openKeyboardSettings(sender)
        }
    }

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

    @objc private func copyAppPath(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(parentIMEBundleURL.path, forType: .string)
        copyPathButton.title = "✓ コピーしました"
        copyResetWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.copyPathButton.title = "パスをコピー"
        }
        copyResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }

    @objc private func revealAppInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([parentIMEBundleURL])
    }

    @objc private func openSettings(_ sender: Any?) {
        guard detectConflictingIMEBundleURL() == nil else {
            conflictingIMEBundleURL = detectConflictingIMEBundleURL()
            updateStepBadges()
            return
        }
        let requestID = UUID().uuidString
        ensureParentIMERunningIfSafe { [weak self] launchedFresh in
            guard let self, self.conflictingIMEBundleURL == nil else { return }
            let path = self.parentIMEBundleURL.path
            let userInfo: [AnyHashable: Any] = [
                TyperetSetupIPC.requestIDUserInfoKey: requestID
            ]
            DistributedNotificationCenter.default().postNotificationName(
                TyperetSetupIPC.requestOpenSettingsNotification,
                object: path,
                userInfo: userInfo,
                deliverImmediately: true
            )
            // Only retry when the parent IME was just launched and might still be
            // registering its observer; the receiver deduplicates by requestID.
            if launchedFresh {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    DistributedNotificationCenter.default().postNotificationName(
                        TyperetSetupIPC.requestOpenSettingsNotification,
                        object: path,
                        userInfo: userInfo,
                        deliverImmediately: true
                    )
                }
            }
        }
    }

    @objc private func openFAQ(_ sender: Any?) {
        if let url = URL(string: "https://typeret.app/faq/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func finishOnboarding(_ sender: Any?) {
        window?.close()
    }
}
