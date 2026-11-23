package import AppKit

/// The card column and placeholder measurements for pinned messages in DESIGN §3.13.7.
nonisolated package struct PinnedMessagesLayout {
    /// The column's widest fitting size.
    package static let columnWidth: CGFloat = 820
    /// The column's leading and trailing insets.
    package static let sideInset: CGFloat = 20
    /// The gap between cards.
    package static let gap: CGFloat = 8
    /// The message's inset inside its card.
    package static let padding: CGFloat = 12
    /// The pinned message card's continuous radius.
    package static let radius: CGFloat = 10
    /// The unresolved message's reserved height.
    package static let skeletonHeight: CGFloat = 64
    /// The initial size before the conversation card lays out.
    package static let initialSize = CGSize(width: 720, height: 520)
    /// The gap from the card top to the first entry is twice the row gap.
    private static let top = 2 * gap
    /// The leading offset to both text bars, measured from the picture's origin.
    private static let skeletonTextInset: CGFloat = 48
    /// The positions and widths of the two C38 placeholder bars.
    private static let skeletonBars: [(top: CGFloat, width: CGFloat)] = [(6, 160), (22, 260)]
    /// The shorter second bar used inside a resolving pin.
    private static let resolvingBarWidth: CGFloat = 240
    /// The full tab's loading state uses three placeholders.
    package static let loadingCardCount = 3
    /// The card's single-point edge.
    package static let borderWidth: CGFloat = 1

    /// The fitted width of the outer cards.
    package let column: CGFloat
    /// The column's position at the viewport's leading edge.
    package let x: CGFloat
    /// The next card's top edge in the document.
    private var y = Self.top

    /// Holds the column at the leading edge in the current writing direction.
    package init(width: CGFloat, rightToLeft: Bool) {
        column = Self.columnWidth(in: width)
        x = rightToLeft ? width - Self.sideInset - column : Self.sideInset
    }

    /// Fits the card column into the tab's available width.
    package static func columnWidth(in width: CGFloat) -> CGFloat {
        max(min(width - 2 * sideInset, columnWidth), 0)
    }

    /// Fits the message inside the card's padding.
    package func messageFrame(height: CGFloat) -> CGRect {
        CGRect(x: Self.padding, y: Self.padding, width: max(column - 2 * Self.padding, 0), height: height)
    }

    /// Places the next card. A temporarily hidden card does not consume a list slot.
    package mutating func append(messageHeight: CGFloat?, visible: Bool) -> CGRect {
        let height = messageHeight.map { $0 + 2 * Self.padding } ?? Self.skeletonHeight
        let frame = CGRect(x: x, y: y, width: column, height: height)
        if visible { y = frame.maxY + Self.gap }
        return frame
    }

    /// The document fills the viewport or grows with the rows and the bottom breathing room.
    package func documentFrame(viewport: CGSize) -> CGRect {
        CGRect(x: 0, y: 0, width: max(viewport.width, 0), height: max(y + Self.gap, viewport.height))
    }

    /// The picture and two text bars for a resolving card or a tab loading placeholder.
    package static func skeleton(inListAt index: Int? = nil) -> (picture: CGPoint, bars: [(origin: CGPoint, width: CGFloat)]) {
        let origin = if let index {
            CGPoint(x: sideInset + padding, y: top + CGFloat(index) * (skeletonHeight + gap) + padding)
        } else {
            CGPoint(x: padding, y: padding)
        }
        let bars = skeletonBars.enumerated().map { offset, bar in
            (origin: CGPoint(x: origin.x + skeletonTextInset, y: origin.y + bar.top),
             width: index == nil && offset == 1 ? resolvingBarWidth : bar.width)
        }
        return (origin, bars)
    }
}

/// The Pins tab's field, scroll viewport and optional overlaid content state.
package final class PinnedMessagesPane: TabContentFocusView {
    /// The native scroller retaining its own navigation and clip view.
    package let scroll = NSScrollView()
    /// The cards' document in reading order.
    package let document: NSView = PinnedMessagesDocument()
    /// The caller places measured message rows within the fitted viewport.
    package var onLayout: ((CGRect) -> Void)?
    /// The current empty, waiting or failed state, when it covers the list.
    private var state: NSView?
    /// The notice beside the retained cards after a failed refresh.
    package private(set) var refreshNotice: InlineNoticeView?
    /// Resolves the header tabs' field in the current appearance.
    private let fill: (NSAppearance) -> NSColor

    /// Sets up the viewport and the supplied accessible list name.
    package init(listLabel: String, fill: @escaping (NSAppearance) -> NSColor) {
        self.fill = fill
        super.init(frame: CGRect(origin: .zero, size: PinnedMessagesLayout.initialSize))
        setAccessibilityElement(false)
        document.setAccessibilityElement(true)
        document.setAccessibilityRole(.list)
        document.setAccessibilityLabel(listLabel)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        addSubview(scroll)
    }

    /// Pane content is supplied by the caller in code.
    package required init?(coder: NSCoder) { nil }

    /// Places cards in reading order from the top.
    override package var isFlipped: Bool { true }

    /// The opaque field behind the scroll view.
    override package var isOpaque: Bool { true }

    /// Paints the tab's field underneath all states.
    override package func draw(_ dirtyRect: NSRect) {
        fill(effectiveAppearance).setFill()
        dirtyRect.fill()
    }

    /// Replaces the visible tab state. A nil state shows the cards and their scroll position.
    package func showState(_ view: NSView?) {
        state?.removeFromSuperview()
        state = view
        scroll.isHidden = view != nil
        if let view { addSubview(view) }
        needsLayout = true
    }

    /// Places refresh feedback outside the scroller so the retained cards keep their reading position.
    package func showRefreshNotice(_ notice: InlineNoticeView?) {
        refreshNotice?.removeFromSuperview()
        refreshNotice = notice
        if let notice { addSubview(notice) }
        needsLayout = true
    }

    /// Places the state and scroll view before the host measures message rows.
    override package func layout() {
        super.layout()
        var viewport = bounds
        if let refreshNotice {
            let layout = PinnedMessagesLayout(width: bounds.width, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
            let gap = PinnedMessagesLayout.gap
            let height = min(refreshNotice.height(forWidth: layout.column), max(bounds.height - 2 * gap, 0))
            viewport.size.height = max(bounds.height - height - 2 * gap, 0)
            refreshNotice.frame = CGRect(x: layout.x, y: viewport.maxY + gap, width: layout.column, height: height)
        }
        scroll.frame = viewport
        state?.frame = bounds
        onLayout?(bounds)
    }
}

/// The Pins scroller's top-down document.
private final class PinnedMessagesDocument: NSView {
    /// The first message is at the top.
    override var isFlipped: Bool { true }
}

/// The passive message face inside a clickable pinned-message card.
package final class PinnedMessageCard: NSView {
    /// The host resolves the card fill and border roles for the current appearance.
    private let colours: (NSAppearance) -> (fill: NSColor, border: NSColor)
    /// A resolving message shows a C38 placeholder inside the same card.
    package var placeholder: NSView? {
        didSet { replacePlaceholder(oldValue) }
    }

    /// Swaps the shown placeholder for the current one and lays the card out again.
    private func replacePlaceholder(_ oldValue: NSView?) {
        oldValue?.removeFromSuperview()
        if let placeholder { addSubview(placeholder) }
        needsLayout = true
    }

    /// Installs the message, whose measured frame is provided by the host.
    package init(message: NSView, colours: @escaping (NSAppearance) -> (fill: NSColor, border: NSColor)) {
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = PinnedMessagesLayout.radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = PinnedMessagesLayout.borderWidth
        setAccessibilityElement(false)
        addSubview(message)
    }

    /// The card is configured in code with its message.
    package required init?(coder: NSCoder) { nil }

    /// The message and skeleton share top-down alignment.
    override package var isFlipped: Bool { true }

    /// The enclosing keyboard target reads the message as a single element.
    override package func accessibilityChildren() -> [Any]? { [] }

    /// The layer carries the card's colours.
    override package var wantsUpdateLayer: Bool { true }

    /// Updates the fill and border to the current appearance.
    override package func updateLayer() {
        let ink = colours(effectiveAppearance)
        layer?.backgroundColor = ink.fill.cgColor
        layer?.borderColor = ink.border.cgColor
    }

    /// The resolving placeholder occupies the same face.
    override package func layout() {
        super.layout()
        placeholder?.frame = bounds
    }

    /// Supplies the system focus mask used by the enclosing keyboard target.
    package static func drawFocusMask(in bounds: CGRect) {
        let radius = PinnedMessagesLayout.radius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
