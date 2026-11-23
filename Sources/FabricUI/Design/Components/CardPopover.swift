package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation

/// Shows a `CardPopoverFrame` beside the view that opened it, as Slack shows its cards and popovers: in a borderless
/// panel of its own, a child of the window, transient as a popover is. A click anywhere outside it, Escape, the app
/// losing focus or its window closing closes it, and `onClose` hears that once; nothing else stays open for it.
///
/// ```swift
/// let popover = CardPopover(content: card)
/// popover.onClose = { forget(card) }
/// popover.show(relativeTo: CGRect(origin: click, size: .zero), of: contentView, placement: .trailing)
/// ```
@MainActor
package final class CardPopover {
    /// Where the card goes against the rect it is shown for.
    package enum Placement: Sendable, Hashable {
        /// Under the rect, leading edges aligned (a row's Ask to Join).
        case below
        /// After the rect, tops aligned (a person clicked in a conversation).
        case trailing
    }

    /// The gap between the rect and the card.
    package static let gap: CGFloat = 4
    /// The cards shown, kept until they close.
    private static var shown: [ObjectIdentifier: CardPopover] = [:]

    /// The content.
    package let content: NSViewController
    /// The frame drawn round it.
    package let frame: CardPopoverFrame
    /// Called once, when the card closes.
    package var onClose: (@MainActor () -> Void)?
    /// Whether it closed.
    package private(set) var isClosed = false
    /// The panel, while shown.
    package private(set) var panel: CardPopoverPanel?
    /// The local monitor of clicks outside the card.
    private var monitor: Any?
    /// The application's deactivation and the window's closing.
    private var observations: [NotificationObservation] = []
    /// The contrast the frame's look reads.
    private let setting: CardPopoverSetting

    /// The display options' contrast. A window whose appearance reports Increase Contrast needs none; an offscreen
    /// render, whose appearance never does, gets it from its host as a form surface does (`FormSurfaceView.contrast`).
    package var contrast: ContrastSetting {
        get { setting.contrast }
        set {
            guard newValue != setting.contrast else { return }
            setting.contrast = newValue
            frame.needsLayout = true
        }
    }

    /// A card holding `content` at its preferred size (or its view's fitting size).
    package init(content: NSViewController) {
        self.content = content
        let view = content.view
        var size = content.preferredContentSize
        if size.width <= 0 || size.height <= 0 {
            view.layoutSubtreeIfNeeded()
            size = view.fittingSize
        }
        view.frame = CGRect(origin: .zero, size: size)
        let setting = CardPopoverSetting()
        self.setting = setting
        frame = CardPopoverFrame(content: view) { appearance in
            let palette = DesignAppearance(appearance, contrast: setting.contrast)
            let shadow = CardShadow.shadows(in: palette).last.map {
                CardPopoverFrame.Shadow(ink: $0.colour.color, radius: $0.blur / 2, offset: CGSize(width: 0, height: -$0.offsetY / 2))
            }
            return CardPopoverFrame.Look(fill: FabricColor.resolved(.cardBackground, in: palette).color,
                                         edge: FabricColor.resolved(.hairline, in: palette).color, shadow: shadow)
        }
    }

    /// The card's size on screen, its shadow's margin included.
    package var size: CGSize {
        frame.frame.size
    }

    /// Shows the card at `placement` against `rect` of `view`, inside the screen's visible frame.
    package func show(relativeTo rect: CGRect, of view: NSView, placement: Placement) {
        guard !isClosed, panel == nil, let window = FormKit.window(of: view) else {
            return
        }
        let anchor = window.convertToScreen(view.convert(rect, to: nil))
        let margin = CardPopoverFrame.margin
        var origin: CGPoint
        switch placement {
        case .below:
            origin = CGPoint(x: anchor.minX - margin, y: anchor.minY - Self.gap - size.height + margin)
        case .trailing:
            origin = CGPoint(x: anchor.maxX + Self.gap - margin, y: anchor.maxY - size.height + margin)
        }
        if let visible = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX - margin), visible.maxX - size.width + margin)
            origin.y = min(max(origin.y, visible.minY - margin), visible.maxY - size.height + margin)
        }
        let panel = CardPopoverPanel(contentRect: CGRect(origin: origin, size: size))
        panel.appearance = view.effectiveAppearance
        panel.contentView = frame
        panel.cancelled = { [weak self] in
            self?.close()
        }
        self.panel = panel
        Self.shown[ObjectIdentifier(self)] = self
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel {
                    self.close()
                }
            }
            return event
        }
        observations = [
            NotificationObservation(center: .default, names: [NSApplication.didResignActiveNotification], object: nil, delivery: .duringPost) { [weak self] in
                self?.close()
            },
            NotificationObservation(center: .default, names: [NSWindow.willCloseNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.close()
            },
        ]
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Closes the card, as a click outside it does: it hides, and `onClose` hears it once.
    package func close() {
        guard !isClosed else {
            return
        }
        isClosed = true
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        observations = []
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        Self.shown[ObjectIdentifier(self)] = nil
        let closed = onClose
        onClose = nil
        closed?()
    }
}

/// The borderless panel a `CardPopover` shows in: clear outside the card, key so the card takes Return, Escape and typing,
/// never main, and Escape closes it.
package final class CardPopoverPanel: NSPanel {
    /// Escape.
    var cancelled: () -> Void = {}

    /// A clear panel at `contentRect`.
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
    }

    /// The card takes the keyboard.
    override package var canBecomeKey: Bool {
        true
    }

    /// The window under it stays main.
    override package var canBecomeMain: Bool {
        false
    }

    /// Escape closes the card.
    override package func cancelOperation(_ sender: Any?) {
        cancelled()
    }
}

/// The contrast a card popover's look reads, shared with the frame's look before the popover finishes initialising.
@MainActor
private final class CardPopoverSetting {
    /// The display options' contrast.
    var contrast: ContrastSetting = .standard
}
