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
        /// Above the anchor, switching below near the top edge of the display.
        case above(alignLeading: Bool)
        /// After the rect, tops aligned (a person clicked in a conversation).
        case trailing
        /// `gap` after the rect, its top `rise` above the rect's (a hover card beside a message's picture).
        case beside(gap: CGFloat, rise: CGFloat)
        /// Its body over the rect itself (a rail tab's peek card).
        case body
    }

    /// The gap between the rect and the card.
    package static let gap: CGFloat = 4
    /// The cards shown, kept until they close.
    private static var shown: [ObjectIdentifier: CardPopover] = [:]

    package private(set) var content: NSViewController
    /// The frame drawn round it.
    package let frame: CardPopoverFrame
    /// Called once, when the card closes.
    package var onClose: (@MainActor () -> Void)?
    /// A nested page can handle Escape by returning to its parent in the same card.
    package var onEscape: (@MainActor () -> Bool)?
    package private(set) var isClosed = false
    /// The panel, while shown.
    package private(set) var panel: CardPopoverPanel?
    /// A toggle anchor dismisses an already-open panel on mouse-down without reopening it on mouse-up.
    package var togglesFromAnchor = false
    /// The local monitor of clicks outside the card.
    private var monitor: Any?
    /// The presenting control used for placement and click-again dismissal.
    private weak var anchorView: NSView?
    /// The original anchor in the presenting view’s local coordinates.
    private var anchorRect = CGRect.zero
    /// The edge used again whenever the open card changes size.
    private var placement = Placement.below
    /// The application's deactivation and the window's closing.
    private var observations: [NotificationObservation] = []
    /// The contrast the frame's look reads.
    private let setting: CardPopoverSetting
    private let usesWindowShadow: Bool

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

    /// A card holding `content` at its preferred size (or its view's fitting size), filled with `fill`.
    package init(content: NSViewController, fill: ColourRole = .cardBackground, usesWindowShadow: Bool = false, fillsPane: Bool = false) {
        self.content = content
        self.usesWindowShadow = usesWindowShadow
        let view = content.view
        var size = content.preferredContentSize
        if size.width <= 0 || size.height <= 0 {
            view.layoutSubtreeIfNeeded()
            size = view.fittingSize
        }
        view.frame = CGRect(origin: .zero, size: size)
        let setting = CardPopoverSetting()
        self.setting = setting
        let padding = fillsPane ? 0 : usesWindowShadow ? CardPopoverFrame.ring : CardPopoverFrame.margin
        frame = CardPopoverFrame(content: view, padding: padding) { appearance in
            let palette = DesignAppearance(appearance, contrast: setting.contrast)
            let shadow = (usesWindowShadow || fillsPane ? nil : CardShadow.shadows(in: palette).last).map {
                CardPopoverFrame.Shadow(ink: $0.colour.color, radius: $0.blur / 2, offset: CGSize(width: 0, height: -$0.offsetY / 2))
            }
            return CardPopoverFrame.Look(fill: FabricColor.resolved(fill, in: palette).color,
                                         edge: fillsPane ? .clear : FabricColor.resolved(.cardPopoverRing, in: palette).color, shadow: shadow)
        }
    }

    package var cornerRadius: CGFloat {
        get { frame.cornerRadius }
        set { frame.cornerRadius = newValue }
    }

    /// The card's size on screen, its shadow's margin included.
    package var size: CGSize {
        frame.frame.size
    }

    /// Shows the card at `placement` against `rect` of `view`, inside the screen's visible frame; a card that does not
    /// take the keyboard leaves the key window as it was.
    package func show(relativeTo rect: CGRect, of view: NSView, placement: Placement, takesKeyboard: Bool = true) {
        guard !isClosed, panel == nil, let window = FormKit.window(of: view) else {
            return
        }
        anchorView = view
        anchorRect = rect
        self.placement = placement
        let panel = CardPopoverPanel(contentRect: panelRect(size: size, view: view, window: window))
        panel.hasShadow = usesWindowShadow
        panel.takesKeyboard = takesKeyboard
        panel.appearance = view.effectiveAppearance
        panel.contentView = frame
        panel.cancelled = { [weak self] in
            if let self, onEscape?() != true { close() }
        }
        self.panel = panel
        Self.shown[ObjectIdentifier(self)] = self
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return false }
                if self.togglesFromAnchor, event.type == .leftMouseDown, let anchor = self.anchorView,
                   let parent = panel.parent, let eventWindow = event.window, eventWindow === parent || eventWindow === panel {
                    let screenPoint = eventWindow.convertPoint(toScreen: event.locationInWindow)
                    let point = anchor.convert(parent.convertPoint(fromScreen: screenPoint), from: nil)
                    if anchor.bounds.contains(point) {
                        self.close()
                        return true
                    }
                }
                if event.window !== panel { self.close() }
                return false
            }
            return consumed ? nil : event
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
        if takesKeyboard {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
    }

    /// Switches between pages of the same menu without dismissing its window or transferring focus to its parent.
    package func replaceContent(with controller: NSViewController) {
        content = controller
        frame.replaceContent(with: controller.view)
        resizeContent(to: controller.preferredContentSize)
        frame.layoutSubtreeIfNeeded()
    }

    /// Resizes the open panel in place, preserving its key view and anchoring its top to the same control.
    package func resizeContent(to contentSize: CGSize) {
        let size = CardPopoverFrame.size(for: contentSize, padding: frame.padding)
        guard let panel, let view = anchorView, let window = panel.parent, panel.frame.size != size else { return }
        panel.setFrame(panelRect(size: size, view: view, window: window), display: true, animate: false)
    }

    /// Move and resize a body positioned by its presenter. A scroll or a window resize can
    /// change the anchor even when the list still has exactly the same dimensions.
    func updateBody(_ rect: CGRect) {
        guard placement == .body, let panel, let view = anchorView, let window = panel.parent else { return }
        anchorRect = rect
        let size = CardPopoverFrame.size(for: rect.size, padding: frame.padding)
        let next = panelRect(size: size, view: view, window: window)
        if next != panel.frame { panel.setFrame(next, display: true, animate: false) }
    }

    /// Positions the card against its original anchor and keeps it on the available screen.
    private func panelRect(size: CGSize, view: NSView, window: NSWindow) -> CGRect {
        let anchor = window.convertToScreen(view.convert(anchorRect, to: nil))
        let margin = frame.padding
        var origin: CGPoint
        switch placement {
        case .below:
            origin = CGPoint(x: anchor.minX - margin, y: anchor.minY - Self.gap - size.height + margin)
        case .above(let alignLeading):
            let rightToLeft = view.userInterfaceLayoutDirection == .rightToLeft
            let x = alignLeading ? (rightToLeft ? anchor.maxX - size.width + margin : anchor.minX - margin) : anchor.midX - size.width / 2
            let y = anchor.maxY + Self.gap - margin
            let aboveFits = window.screen.map { y + size.height - margin <= $0.visibleFrame.maxY } ?? true
            origin = CGPoint(x: x, y: aboveFits ? y : anchor.minY - Self.gap - size.height + margin)
        case .trailing:
            origin = CGPoint(x: anchor.maxX + Self.gap - margin, y: anchor.maxY - size.height + margin)
        case .beside(let gap, let rise):
            origin = CGPoint(x: anchor.maxX + gap - margin, y: anchor.maxY + rise - size.height + margin)
        case .body:
            origin = CGPoint(x: anchor.minX - margin, y: anchor.minY - margin)
        }
        // A list filling a pane tracks its host even across display edges.
        if margin > 0, let visible = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX - margin), visible.maxX - size.width + margin)
            origin.y = min(max(origin.y, visible.minY - margin), visible.maxY - size.height + margin)
        }
        return CGRect(origin: origin, size: size)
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
package final class CardPopoverPanel: NSPanel, ShortcutWindowDispatching {
    package lazy var shortcuts = ShortcutDispatcher()

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        takesRegisteredShortcut(event) || super.performKeyEquivalent(with: event)
    }

    /// Escape.
    var cancelled: () -> Void = {}
    /// Whether it may become key; a hover card never does.
    var takesKeyboard = true

    /// A clear panel at `contentRect`.
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
    }

    /// The card takes the keyboard, unless it is a hover card.
    override package var canBecomeKey: Bool {
        takesKeyboard
    }

    /// The window under it stays main.
    override package var canBecomeMain: Bool {
        false
    }

    /// The key belongs to the panel even just after navigating away from its search field.
    /// A composing input method gets its usual first Escape to discard marked text.
    override package func sendEvent(_ event: NSEvent) {
        if ShellWindow.isEscape(event), (firstResponder as? any NSTextInputClient)?.hasMarkedText() != true {
            cancelOperation(nil)
            return
        }
        super.sendEvent(event)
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
