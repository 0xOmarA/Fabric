package import AppKit
internal import FabricCore
internal import FabricPresentation

/// Slack's popover card (`people/023`, `people/024`; its filter popovers, `search/048`): a white card of its own, 8 pt
/// corners, a 1 pt `hairline` edge on `cardBackground` and the soft card shadow, with no arrow and no system popover
/// material. It holds a person's profile card and Ask to Join's request field. The frame leaves `margin` round the card
/// for the shadow, so a render of the frame shows the card as the screen does.
///
/// ```swift
/// let frame = CardPopoverFrame(content: card.view)
/// frame.frame.size = CardPopoverFrame.size(for: card.view.frame.size)
/// ```
package final class CardPopoverFrame: NSView {
    /// The card's corner radius: Slack's 8 pt.
    package static let radius: CGFloat = 8
    /// The room round the card for its shadow.
    package static let margin: CGFloat = 24

    /// The content, filling the card.
    package let content: NSView
    /// The card: its fill, its edge, and the clip of the content to its corners.
    package let card = NSView()
    /// The card's edge, drawn over the content.
    private let edge = InsideEdgeLayer()

    /// A frame round `content`.
    package init(content: NSView) {
        self.content = content
        content.translatesAutoresizingMaskIntoConstraints = true
        super.init(frame: CGRect(origin: .zero, size: Self.size(for: content.frame.size)))
        wantsLayer = true
        layer?.masksToBounds = false
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.radius
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.addSubview(content)
        addSubview(card)
        layer?.addSublayer(edge)
    }

    /// Frames are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The frame's size for content of `size`.
    package static func size(for size: CGSize) -> CGSize {
        CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the card and its content inside the margin, and colours the card, its edge and its shadow.
    override package func layout() {
        super.layout()
        let rect = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        card.frame = rect
        content.frame = card.bounds
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        edge.place(in: rect, radius: Self.radius, width: 1, colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
        if let soft = CardShadow.shadows(in: appearance).last {
            layer?.shadowOpacity = 1
            layer?.shadowColor = soft.colour.color.cgColor
            layer?.shadowRadius = soft.blur / 2
            layer?.shadowOffset = CGSize(width: 0, height: -soft.offsetY / 2)
            layer?.shadowPath = Shapes.continuousRoundedRect(rect, radius: Self.radius)
        } else {
            layer?.shadowOpacity = 0
        }
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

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
        frame = CardPopoverFrame(content: view)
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
