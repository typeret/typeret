import AppKit
import TyperetInputMethodCore

private final class TyperetUpdateNonActivatingBannerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Non-activating top-right floating banner that notifies the user once per
/// new version without stealing focus from active typing.
@MainActor
final class TyperetUpdateBannerController {
    static let shared = TyperetUpdateBannerController()

    private static let autoDismissSeconds: TimeInterval = 14.0
    private static let bannerWidth: CGFloat = 356

    private var panel: TyperetUpdateNonActivatingBannerPanel?
    private let headerLabel = NSTextField(labelWithString: "typeret アップデート")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let skipButton = NSButton(title: "スキップ", target: nil, action: nil)
    private let laterButton = NSButton(title: "後で", target: nil, action: nil)
    private let updateButton = NSButton(title: "アップデート", target: nil, action: nil)

    private var pendingManifest: TyperetUpdateManifest?
    private var currentManifest: TyperetUpdateManifest?
    private var autoDismissTimer: Timer?
    private var isTypingActive = false

    var isShowing: Bool {
        currentManifest != nil
    }

    private init() {}

    func enqueue(_ manifest: TyperetUpdateManifest) {
        if currentManifest == manifest || pendingManifest == manifest {
            return
        }
        pendingManifest = manifest
        presentIfReady()
    }

    func setTypingActive(_ active: Bool) {
        let wasActive = isTypingActive
        isTypingActive = active
        if wasActive && !active {
            presentIfReady()
        }
    }

    func dismissIfShowing(matching manifest: TyperetUpdateManifest? = nil) {
        if let manifest {
            if pendingManifest == manifest {
                pendingManifest = nil
            }
            if currentManifest == manifest {
                hideCurrentBanner()
            }
            return
        }
        pendingManifest = nil
        hideCurrentBanner()
    }

    func presentIfReady() {
        guard currentManifest == nil,
              !isTypingActive,
              !TyperetAutoDictionaryBannerController.shared.isShowing,
              let manifest = pendingManifest
        else {
            return
        }
        pendingManifest = nil
        showBanner(for: manifest)
    }

    private func ensurePanel() -> TyperetUpdateNonActivatingBannerPanel {
        if let panel {
            return panel
        }
        let newPanel = TyperetUpdateNonActivatingBannerPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.bannerWidth, height: 96),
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
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 2

        skipButton.bezelStyle = .rounded
        skipButton.controlSize = .small
        skipButton.target = self
        skipButton.action = #selector(handleSkip(_:))

        laterButton.bezelStyle = .rounded
        laterButton.controlSize = .small
        laterButton.target = self
        laterButton.action = #selector(handleLater(_:))

        updateButton.bezelStyle = .rounded
        updateButton.controlSize = .small
        updateButton.bezelColor = .controlAccentColor
        updateButton.target = self
        updateButton.action = #selector(handleUpdate(_:))

        let textStack = NSStackView(views: [headerLabel, titleLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let buttonStack = NSStackView(views: [skipButton, laterButton, updateButton])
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

    private func showBanner(for manifest: TyperetUpdateManifest) {
        currentManifest = manifest
        TyperetUpdateController.shared.markBannerPresented(for: manifest)

        let panel = ensurePanel()
        titleLabel.stringValue = "typeret v\(manifest.version) が利用可能です"
        if let summary = manifest.singleLineReleaseNotesSummary {
            detailLabel.stringValue = summary
        } else {
            detailLabel.stringValue = "クリックするとダウンロードしてインストーラを開きます"
        }

        panel.contentView?.layoutSubtreeIfNeeded()
        let fittingHeight = max(88, panel.contentView?.fittingSize.height ?? 96)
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
                self?.hideCurrentBanner()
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

    private func hideCurrentBanner() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        currentManifest = nil
        guard let panel else {
            TyperetAutoDictionaryBannerController.shared.presentIfReady()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentManifest == nil {
                    self.panel?.orderOut(nil)
                    TyperetAutoDictionaryBannerController.shared.presentIfReady()
                }
            }
        })
    }

    @objc private func handleSkip(_ sender: Any?) {
        if let manifest = currentManifest {
            TyperetUpdateController.shared.skipUpdate(manifest)
        }
        hideCurrentBanner()
    }

    @objc private func handleLater(_ sender: Any?) {
        hideCurrentBanner()
    }

    @objc private func handleUpdate(_ sender: Any?) {
        guard let manifest = currentManifest else { return }
        hideCurrentBanner()
        TyperetSettingsWindowController.shared.showWindow(nil, selecting: .general)
        TyperetUpdateController.shared.downloadAndOpenInstaller(for: manifest)
    }
}
