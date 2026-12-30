package import AppKit

/// Measured anatomy for a mention card or a virtualized thread card (DESIGN.md 3.5.6 and C54).
nonisolated package enum ActivityCardGeometry {
    /// The neutral gutter outside a mention card.
    package static let mentionGutter: CGFloat = 8
    /// The maximum message preview lines.
    package static let mentionPreviewLines = 4
    /// Space between the edges of two mention cards.
    private static let mentionGap: CGFloat = 6
    /// Internal horizontal space at either end of a mention card.
    private static let mentionPadding: CGFloat = 12
    /// The shared radius of the neutral cards.
    static let radius: CGFloat = 8
    /// The hairline edge around a card.
    static let borderWidth: CGFloat = 1
    /// Width of the focused keyboard outline.
    static let focusWidth: CGFloat = 2
    /// The measured bold room name in a thread heading.
    package static let threadTitleSize: CGFloat = 15
    /// Height of a thread heading above its transcript card: Slack's Threads view's heading band over a channel's thread,
    /// 68.5 px, to the whole point (the reference Slack, 2026-12-05).
    package static let threadHeadHeight: CGFloat = 68
    /// A thread card's top to its root's row: Slack's Threads view pads its root 20 px inside the card's 1 px edge, and
    /// the row keeps 8 pt over its avatar (the reference Slack, 2026-12-05).
    package static let threadTopHeight: CGFloat = 13
    /// A thread card's reply row to its bottom: under its reply box Slack's card keeps the 24 px typing line and its
    /// 1 px edge, and the reply row's own space under the box holds all but 5 pt of them (the reference Slack,
    /// 2026-12-05).
    package static let threadBottomHeight: CGFloat = 5
    /// A thread card's content inset on each side: Slack pads its messages and its reply box 20 px inside the card's
    /// 1 px edge, so the avatars and the box share one edge (the reference Slack, 2026-12-05).
    package static let threadContentInset: CGFloat = 21
    /// Gap between thread cards: the 8 px Slack's Threads view leaves under each card (the reference Slack, 2026-12-05).
    package static let threadGapHeight: CGFloat = 8
    /// The corners of a thread card: Slack's Threads view's 12 px (the reference Slack, 2026-12-05).
    package static let threadRadius: CGFloat = 12
    /// The thread card's neutral field margin.
    package static let threadFieldMargin: CGFloat = 16
    /// The height of the thread's show-more action.
    package static let threadMoreHeight: CGFloat = 28
    /// The mention sender's measured portrait size.
    package static let mentionPortraitSide: CGFloat = 28
    /// The portrait, sender and time start the row together.
    private static let senderTop: CGFloat = 7
    /// The height of the sender's line.
    private static let senderHeight: CGFloat = 18
    /// The gap between the sender and preview text.
    private static let previewGap: CGFloat = 2
    /// Breathing room under the last line.
    private static let bottomPadding: CGFloat = 7
    /// The space between the picture and the text columns.
    private static let portraitGap: CGFloat = 8

    /// The table estimates two lines until it measures the excerpt.
    private static let chrome = senderTop + senderHeight + previewGap + bottomPadding + mentionGap
    package static let mentionHeight = chrome + 34

    /// The wide reading pane uses message type. The sidebar uses compact type.
    package static func readingWidth(_ width: CGFloat) -> Bool { width >= 500 }

    /// Only the excerpt wraps. Limit both the displayed lines and the work
    /// to size a long paste when a conversation has many unread messages.
    package static func height(for excerpt: String, width: CGFloat, font: NSFont) -> CGFloat {
        let available = width - 2 * (mentionGutter + mentionPadding) - mentionPortraitSide - portraitGap - 4
        let limit = CGFloat(mentionPreviewLines) * (readingWidth(width) ? 20 : 17)
        guard available > 0 else { return mentionHeight }
        return chrome + excerptHeight(excerpt, width: available, font: font, limit: limit)
    }

    /// Bound layout work for long messages and drafts in scrolling lists.
    package static func excerptHeight(_ excerpt: String, width: CGFloat, font: NSFont, limit: CGFloat) -> CGFloat {
        guard width > 0, excerpt.utf8.count <= 512 else { return limit }
        let text = NSAttributedString(string: excerpt, attributes: [.font: font])
        let setter = CTFramesetterCreateWithAttributedString(text)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return min(limit, max(18, ceil(size.height) + 2))
    }

    /// Paths, labels, and the picture use the same top-down coordinates.
    package struct MentionFrames: Equatable {
        /// The painted card, excluding the neutral gutters.
        package let card: CGRect
        /// The time beside the sender.
        package let context: CGRect
        /// The sender's portrait.
        package let portrait: CGRect
        package let sender: CGRect
        /// The bounded excerpt.
        package let preview: CGRect
    }

    /// The card sits in a row with neutral space outside its border.
    package static func mention(in bounds: CGRect, timeWidth: CGFloat = 0, nameWidth: CGFloat = .greatestFiniteMagnitude) -> MentionFrames {
        let card = CGRect(
            x: bounds.minX + mentionGutter, y: bounds.minY + mentionGap / 2,
            width: max(bounds.width - 2 * mentionGutter, 0), height: max(bounds.height - mentionGap, 0))
        let leading = card.minX + mentionPadding
        let trailing = card.maxX - mentionPadding
        let textLeading = leading + mentionPortraitSide + portraitGap
        let portrait = CGRect(x: leading, y: card.minY + senderTop, width: mentionPortraitSide, height: mentionPortraitSide)
        let width = max(trailing - textLeading, 0)
        let time = min(timeWidth, floor(width * 0.48))
        let maximum = max(0, width - time - (time > 0 ? 6 : 0))
        let name = readingWidth(bounds.width) ? min(maximum, nameWidth) : maximum
        let sender = CGRect(x: textLeading, y: portrait.minY, width: name, height: senderHeight)
        let context = CGRect(x: sender.maxX + (time > 0 ? 6 : 0), y: sender.minY + 1, width: time, height: senderHeight - 1)
        let preview = CGRect(x: textLeading, y: sender.maxY + previewGap, width: width, height: max(0, bounds.height - chrome))
        return MentionFrames(card: card, context: context, portrait: portrait, sender: sender, preview: preview)
    }

    /// The side of the conversation's glyph before a thread heading's name, Slack's 12 pt hash or padlock.
    package static let threadHeadingGlyphSide: CGFloat = 12

    /// The upper and lower labels of a thread header, above its card and outside the clipped transcript, and the
    /// conversation's glyph before the name when it has one (`glyph`), as Slack's Threads view sets its head, measured
    /// from the card's leading edge and its top edge under the head. A label draws its words 2 pt inside its frame, so
    /// each frame stands 2 pt before its words; the glyph's foot stands on the name's baseline.
    package static func threadHeading(in bounds: CGRect, flipped: Bool, glyph: Bool = false)
        -> (title: CGRect, people: CGRect, glyph: CGRect)
    {
        let inset: CGFloat = 9
        let peopleInset: CGFloat = 10
        let titleInset: CGFloat = glyph ? 26 : inset
        let peopleBottom: CGFloat = 10.5
        let titleBottom: CGFloat = 29
        let titleHeight: CGFloat = 21
        let peopleHeight: CGFloat = 18
        // The name's baseline, 15 pt under its label's top.
        let glyphFoot: CGFloat = titleBottom + titleHeight - 15
        let side = threadHeadingGlyphSide
        let glyphX: CGFloat = 12.5
        let titleY = flipped ? bounds.maxY - titleBottom - titleHeight : bounds.minY + titleBottom
        let peopleY = flipped ? bounds.maxY - peopleBottom - peopleHeight : bounds.minY + peopleBottom
        let glyphY = flipped ? bounds.maxY - glyphFoot - side : bounds.minY + glyphFoot
        return (
            CGRect(x: bounds.minX + titleInset, y: titleY, width: max(bounds.width - titleInset - inset, 0), height: titleHeight),
            CGRect(x: bounds.minX + peopleInset, y: peopleY, width: max(bounds.width - peopleInset - inset, 0), height: peopleHeight),
            CGRect(x: bounds.minX + glyphX, y: glyphY, width: side, height: side)
        )
    }
}

/// The neutral activity card's foreground cues keep the same path as its fill.
package enum ActivityCard {
    /// The row's observable selection and keyboard state. A thread card may keep its own embedded message focus.
    package enum State: Equatable {
        /// No row hover or selection.
        case rest
        /// Pointer over an unselected row.
        case hovered
        /// Chosen row in a table that is no longer the key view.
        case selected
        /// Chosen row while keyboard input goes to the table.
        case focused
    }

    /// Theme roles resolved by the host for its current appearance.
    package struct Palette {
        /// Opaque card fill.
        let fill: NSColor
        /// Hairline edge.
        let border: NSColor
        /// The pointer's tint.
        let hover: NSColor
        /// The selected row's tint.
        let selection: NSColor
        /// The keyboard selection's outline.
        let focus: NSColor
        /// New thread replies.
        let unread: NSColor

        /// Uses the same roles in AppKit and offscreen scenes.
        package init(fill: NSColor, border: NSColor, hover: NSColor, selection: NSColor, focus: NSColor, unread: NSColor) {
            self.fill = fill
            self.border = border
            self.hover = hover
            self.selection = selection
            self.focus = focus
            self.unread = unread
        }
    }

    /// Selected rows retain their tint while the pointer crosses them or the window loses focus.
    package static func state(hovered: Bool, selected: Bool, emphasized: Bool) -> State {
        if selected {
            return emphasized ? .focused : .selected
        }
        return hovered ? .hovered : .rest
    }

    /// Draws one edge and fill, its corners `radius` round. Callers with virtualized transcript rows supply unread bands
    /// in their own coordinates.
    package static func draw(
        in bounds: CGRect, state: State, palette: Palette, unreadBands: [CGRect] = [], washBands: [CGRect] = [], wash: NSColor? = nil,
        radius: CGFloat = ActivityCardGeometry.radius
    ) {
        let borderWidth = ActivityCardGeometry.borderWidth
        let outer = bounds
        let frame = outer.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
        guard frame.width > 0, frame.height > 0 else {
            return
        }
        // The fill takes the whole card and the edge lies inside it, over the fill, as a CSS border does.
        let path = NSBezierPath(roundedRect: outer, xRadius: radius, yRadius: radius)
        let edge = NSBezierPath(roundedRect: frame, xRadius: radius - borderWidth / 2, yRadius: radius - borderWidth / 2)
        palette.fill.setFill()
        path.fill()
        if !unreadBands.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            palette.unread.setFill()
            let inside = frame.insetBy(dx: borderWidth, dy: 0)
            for band in unreadBands {
                band.intersection(inside).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        if let wash, !washBands.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            wash.setFill()
            for band in washBands {
                band.intersection(outer).fill(using: .sourceOver)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        switch state {
        case .rest: break
        case .hovered:
            palette.hover.setFill()
            path.fill()
        case .selected, .focused:
            palette.selection.setFill()
            path.fill()
        }
        palette.border.setStroke()
        edge.lineWidth = borderWidth
        edge.stroke()
        if state == .focused {
            let width = ActivityCardGeometry.focusWidth
            let outline = NSBezierPath(roundedRect: frame.insetBy(dx: width / 2, dy: width / 2), xRadius: radius - width / 2, yRadius: radius - width / 2)
            palette.focus.setStroke()
            outline.lineWidth = width
            outline.stroke()
        }
    }
}

/// The plain field shared by the mentions list and the virtualized Threads tab.
package final class ActivityCardField: ProgrammaticView {
    /// The neutral background role for this appearance.
    private let fill: NSColor

    /// A field that fills its bounds, including the gutters between cards.
    package init(fill: NSColor) {
        self.fill = fill
        super.init(frame: .zero)
    }

    /// The field fills all dirty pixels.
    package override var isOpaque: Bool { true }

    /// Keeps the existing scroll view and card content above an opaque neutral background. The dirty rectangle can reach
    /// past the bounds of a view that does not clip to them (macOS 14 on), so the fill keeps to the field, never over a
    /// header above it.
    package override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}

/// An activity card behind a single table row. Grouped rows use the same painter on their full viewport span.
package final class ActivityCardSurface: ProgrammaticView {
    /// The observer covering the visible card.
    private var tracking: NSTrackingArea?
    /// Whether the pointer is over the current row.
    private var hovered = false
    /// Whether the table selected this row.
    private var selected = false
    /// Whether keyboard input reaches the table.
    private var emphasized = false
    /// The active appearance's roles.
    package var palette: ActivityCard.Palette {
        didSet { needsDisplay = true }
    }

    /// The card is positioned by the row's measurement.
    package init(palette: ActivityCard.Palette) {
        self.palette = palette
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Updates selection and AppKit keyboard emphasis at once.
    package func showSelection(_ selected: Bool, emphasized: Bool) {
        self.selected = selected
        self.emphasized = emphasized
        needsDisplay = true
    }

    /// Applies hover from the tracking area or the offscreen gallery.
    package func showHover(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
    }

    /// Drops the former row's pointer and selection state before the same object displays another result.
    package func reset() {
        showHover(false)
        showSelection(false, emphasized: false)
    }

    /// The enclosing table still owns every click in a row.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Observe only the card under the pointer, even as the scroll view clips it.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Shows hover on an unselected card.
    package override func mouseEntered(with event: NSEvent) {
        showHover(true)
    }

    /// Removes hover from the prior card.
    package override func mouseExited(with event: NSEvent) {
        showHover(false)
    }

    /// An outline is distinct from hover and ordinary selection.
    package override func draw(_ dirtyRect: NSRect) {
        let state = ActivityCard.state(hovered: hovered, selected: selected, emphasized: emphasized)
        guard state != .rest else { return }
        ActivityCard.draw(in: bounds, state: state, palette: palette)
    }
}
