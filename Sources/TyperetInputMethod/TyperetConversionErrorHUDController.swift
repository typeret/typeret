import AppKit
import TyperetInputMethodCore

private final class TyperetConversionErrorNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Non-activating lightweight HUD toast that surfaces conversion API errors
/// directly near the active caret (falling back to the top-right corner when
/// the client cannot report a valid caret rectangle) without stealing focus or
/// intercepting mouse/keyboard input.
@MainActor
final class TyperetConversionErrorHUDController {
    static let shared = TyperetConversionErrorHUDController()

    private static let autoDismissSeconds: TimeInterval = 4.0
    private static let minWidth: CGFloat = 224
    private static let maxWidth: CGFloat = 340
    private static let bannerOverlapOffset: Double = 108

    private var panel: TyperetConversionErrorNonActivatingPanel?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private var autoDismissTimer: Timer?
    private var presentationToken: UInt64 = 0
    private(set) var isShowing = false

    private init() {}

    func show(_ notice: TyperetConversionErrorNotice, caretRect: CGRect?) {
        let panel = ensurePanel()
        let wasShowing = isShowing
        isShowing = true
        presentationToken &+= 1
        let token = presentationToken

        configureContent(for: notice)

        let panelSize = measuredPanelSize(for: panel)
        let screens = NSScreen.screens.map { screen in
            TyperetHUDScreenBounds(
                frame: TyperetHUDRect(rect: screen.frame),
                visibleFrame: TyperetHUDRect(rect: screen.visibleFrame)
            )
        }
        let fallbackNSScreen = fallbackScreen()
        let fallbackBounds = TyperetHUDScreenBounds(
            frame: TyperetHUDRect(rect: fallbackNSScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)),
            visibleFrame: TyperetHUDRect(rect: fallbackNSScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        )
        let hasTopRightBanner = TyperetAutoDictionaryBannerController.shared.isShowing
            || TyperetUpdateBannerController.shared.isShowing
        let placement = TyperetHUDPlacement.resolve(
            panelSize: TyperetHUDSize(width: Double(panelSize.width), height: Double(panelSize.height)),
            caretRect: caretRect.map { TyperetHUDRect(rect: $0) },
            screens: screens,
            fallbackScreen: fallbackBounds,
            fallbackTopOffset: hasTopRightBanner ? Self.bannerOverlapOffset : 0
        )

        panel.setFrame(
            NSRect(
                x: placement.frame.x,
                y: placement.frame.y,
                width: placement.frame.width,
                height: placement.frame.height
            ),
            display: true
        )

        if wasShowing {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }

        autoDismissTimer?.invalidate()
        autoDismissTimer = Timer.scheduledTimer(
            withTimeInterval: Self.autoDismissSeconds,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.presentationToken == token else { return }
                self.dismiss(animated: true)
            }
        }
    }

    func dismiss(animated: Bool = false) {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        guard isShowing else {
            return
        }
        isShowing = false
        presentationToken &+= 1
        let token = presentationToken
        guard let panel else {
            return
        }
        if !animated {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShowing, self.presentationToken == token else {
                    return
                }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> TyperetConversionErrorNonActivatingPanel {
        if let panel {
            return panel
        }
        let newPanel = TyperetConversionErrorNonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.minWidth, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .popUpMenu
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.ignoresMouseEvents = true

        let effectView = NSVisualEffectView()
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 10
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .systemOrange
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1

        let textStack = NSStackView(views: [titleLabel, hintLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let rootStack = NSStackView(views: [iconView, textStack])
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 9
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootStack)
        let maxTextWidth = Self.maxWidth - 24 - 18 - 9
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 12),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -12),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 9),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -9),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: maxTextWidth),
            hintLabel.widthAnchor.constraint(lessThanOrEqualToConstant: maxTextWidth),
        ])

        newPanel.contentView = effectView
        self.panel = newPanel
        return newPanel
    }

    private func configureContent(for notice: TyperetConversionErrorNotice) {
        titleLabel.stringValue = notice.title
        hintLabel.stringValue = notice.hint
        let symbolName = Self.symbolName(for: notice.kind)
        if let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: notice.title
        )?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) {
            iconView.image = image
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
    }

    private func measuredPanelSize(for panel: NSPanel) -> NSSize {
        panel.contentView?.layoutSubtreeIfNeeded()
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: Self.minWidth, height: 52)
        let width = min(max(ceil(fitting.width), Self.minWidth), Self.maxWidth)
        let height = max(ceil(fitting.height), 48)
        return NSSize(width: width, height: height)
    }

    private func fallbackScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return containing
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func symbolName(for kind: TyperetConversionErrorKind) -> String {
        switch kind {
        case .offline:
            return "wifi.slash"
        case .timeout:
            return "clock.badge.exclamationmark"
        case .rateLimited:
            return "hourglass"
        case .inputTooLarge, .badRequest:
            return "exclamationmark.circle.fill"
        case .serverUnavailable, .configurationUnavailable, .invalidResponse, .other:
            return "exclamationmark.triangle.fill"
        }
    }
}

private extension TyperetHUDRect {
    init(rect: CGRect) {
        self.init(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }
}
