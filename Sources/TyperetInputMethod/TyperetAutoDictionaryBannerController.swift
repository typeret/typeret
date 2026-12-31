import AppKit
import TyperetInputMethodCore

private final class TyperetNonActivatingBannerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Non-activating top-right floating banner that asks the user to approve or
/// ignore an auto-detected OOV ASCII dictionary candidate with one click,
/// without ever stealing focus from the active typing target.
@MainActor
final class TyperetAutoDictionaryBannerController {
    static let shared = TyperetAutoDictionaryBannerController()

    private static let autoDismissSeconds: TimeInterval = 8.0
    private static let minCooldownBetweenBanners: TimeInterval = 60.0
    private static let bannerWidth: CGFloat = 336

    private var panel: TyperetNonActivatingBannerPanel?
    private let headerLabel = NSTextField(labelWithString: "typeret 辞書登録候補")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let approveButton = NSButton(title: "登録", target: nil, action: nil)
    private let ignoreButton = NSButton(title: "無視", target: nil, action: nil)

    private var queue: [TyperetAutoDictionarySuggestion] = []
    private var queuedOrShownReadings: Set<String> = []
    private var currentSuggestion: TyperetAutoDictionarySuggestion?
    private var autoDismissTimer: Timer?
    private var cooldownTimer: Timer?
    private var lastClosedAt: Date?
    private var isTypingActive = false
    private var suggestionsObserver: NSObjectProtocol?

    var isShowing: Bool {
        currentSuggestion != nil
    }

    private init() {
        suggestionsObserver = NotificationCenter.default.addObserver(
            forName: TyperetAutoDictionaryCoordinator.suggestionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncWithCoordinatorPending()
            }
        }
    }

    func enqueue(_ suggestions: [TyperetAutoDictionarySuggestion]) {
        var didEnqueue = false
        for suggestion in suggestions {
            guard queuedOrShownReadings.insert(suggestion.reading).inserted else {
                continue
            }
            queue.append(suggestion)
            didEnqueue = true
        }
        if didEnqueue {
            presentNextIfReady()
        }
    }

    func setTypingActive(_ active: Bool) {
        let wasActive = isTypingActive
        isTypingActive = active
        if wasActive && !active {
            presentNextIfReady()
        }
    }

    private func syncWithCoordinatorPending() {
        let liveReadings = Set(TyperetAutoDictionaryCoordinator.shared.pendingSuggestions().map(\.reading))
        queue.removeAll { !liveReadings.contains($0.reading) }
        if let current = currentSuggestion, !liveReadings.contains(current.reading) {
            hideCurrentBanner(startCooldown: false)
        }
    }

    func presentIfReady() {
        presentNextIfReady()
    }

    private func presentNextIfReady() {
        guard currentSuggestion == nil,
              !isTypingActive,
              !TyperetUpdateBannerController.shared.isShowing,
              !queue.isEmpty
        else {
            return
        }
        if let lastClosedAt {
            let remaining = Self.minCooldownBetweenBanners - Date().timeIntervalSince(lastClosedAt)
            if remaining > 0.1 {
                scheduleCooldownTimer(delay: remaining)
                return
            }
        }
        cooldownTimer?.invalidate()
        cooldownTimer = nil

        let liveReadings = Set(TyperetAutoDictionaryCoordinator.shared.pendingSuggestions().map(\.reading))
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if liveReadings.contains(next.reading) {
                showBanner(for: next)
                return
            }
        }
    }

    private func scheduleCooldownTimer(delay: TimeInterval) {
        guard cooldownTimer == nil else { return }
        cooldownTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cooldownTimer = nil
                self?.presentNextIfReady()
            }
        }
    }

    private func ensurePanel() -> TyperetNonActivatingBannerPanel {
        if let panel {
            return panel
        }
        let newPanel = TyperetNonActivatingBannerPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.bannerWidth, height: 88),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.ignoresMouseEvents = false

        let effectView = NSVisualEffectView()
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor

        headerLabel.font = .systemFont(ofSize: 11, weight: .medium)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.lineBreakMode = .byTruncatingTail

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1

        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.maximumNumberOfLines = 1

        ignoreButton.bezelStyle = .rounded
        ignoreButton.controlSize = .small
        ignoreButton.target = self
        ignoreButton.action = #selector(handleIgnore(_:))

        approveButton.bezelStyle = .rounded
        approveButton.controlSize = .small
        approveButton.bezelColor = .controlAccentColor
        approveButton.target = self
        approveButton.action = #selector(handleApprove(_:))

        let textStack = NSStackView(views: [headerLabel, titleLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let buttonStack = NSStackView(views: [ignoreButton, approveButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 6

        let spacer = NSView()
        let footerRow = NSStackView(views: [spacer, buttonStack])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY

        let rootStack = NSStackView(views: [textStack, footerRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 11),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -11),
            footerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.bannerWidth - 28),
            detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.bannerWidth - 28),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
        ])

        newPanel.contentView = effectView
        self.panel = newPanel
        return newPanel
    }

    private func showBanner(for suggestion: TyperetAutoDictionarySuggestion) {
        currentSuggestion = suggestion
        let panel = ensurePanel()
        titleLabel.stringValue = "「\(suggestion.surface)」を辞書登録しますか？"
        if suggestion.reading != suggestion.surface {
            detailLabel.stringValue = "読み: \(suggestion.reading)（見逃しても設定→ユーザー辞書から登録可能）"
        } else {
            detailLabel.stringValue = "見逃しても設定→ユーザー辞書から登録できます"
        }

        panel.contentView?.layoutSubtreeIfNeeded()
        let fittingHeight = max(84, panel.contentView?.fittingSize.height ?? 88)
        let screen = screenForBanner()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = visible.maxX - Self.bannerWidth - 16
        let originY = visible.maxY - fittingHeight - 14
        panel.setFrame(
            NSRect(x: originX, y: originY, width: Self.bannerWidth, height: fittingHeight),
            display: true
        )
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }

        autoDismissTimer?.invalidate()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: Self.autoDismissSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hideCurrentBanner(startCooldown: true)
            }
        }
    }

    private func screenForBanner() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return containing
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func hideCurrentBanner(startCooldown: Bool) {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        currentSuggestion = nil
        if startCooldown {
            lastClosedAt = Date()
        }
        guard let panel else {
            presentNextIfReady()
            if !isShowing {
                TyperetUpdateBannerController.shared.presentIfReady()
            }
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentSuggestion == nil {
                    self.panel?.orderOut(nil)
                }
                self.presentNextIfReady()
                if !self.isShowing {
                    TyperetUpdateBannerController.shared.presentIfReady()
                }
            }
        })
    }

    @objc private func handleApprove(_ sender: Any?) {
        guard let suggestion = currentSuggestion else { return }
        _ = try? TyperetAutoDictionaryCoordinator.shared.approve(reading: suggestion.reading)
        hideCurrentBanner(startCooldown: true)
    }

    @objc private func handleIgnore(_ sender: Any?) {
        guard let suggestion = currentSuggestion else { return }
        try? TyperetAutoDictionaryCoordinator.shared.ignore(reading: suggestion.reading)
        hideCurrentBanner(startCooldown: true)
    }
}
