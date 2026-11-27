package import AppKit

/// The bar over the top of a conversation's transcript while it has unread messages (owner report R10, Slack's "12 new
/// messages since 9:14 AM" banner): one glass strip under the header's edge, the jump pills' glass (DESIGN C62) filled
/// with the card's surface inside a 1 pt edge (solid, as Slack's: V2N-21), with
/// the count and the time the first unread message was sent on the leading side, which scroll to the New line, and
/// Mark as Read on the trailing side, which marks the conversation read as Conversation › Mark as Read does.
///
/// It floats over the rows and moves none of them; it shows while the window holds where the unread messages start
/// (`UnreadHold`) and goes when the store counts nothing unread or Mark as Read is pressed. Mark as Read sends a receipt
/// other people may see, so it refuses the click that only brings an inactive window forward (`FirstClick.swift`).
package final class UnreadSinceBar: NSGlassEffectView {
    /// The words, a transparent button over the leading side: a click scrolls to the New line.
    package let jump: NSButton
    /// The words the bar shows.
    package let words: NSTextField
    /// Mark as Read.
    package let markRead: UnreadBarMarkReadButton
    /// The content view, which lays the words and the button out.
    private let content: UnreadSinceBarContent

    /// The bar's height: the jump pills' (2.5 `jumpPill`).
    package static var height: CGFloat {
        TranscriptOverlayMetrics.unreadHeight
    }
    /// How far down the list the bar reaches, from the list's top: `gap` above it and its height.
    package static func cover(gap: CGFloat) -> CGFloat {
        gap + height
    }
    /// The padding inside the bar at each end.
    package static let padding = TranscriptOverlayMetrics.unreadPadding
    /// The width of the bar's edge: the hover bar's stroke.
    package static var edgeWidth: CGFloat {
        HoverBarMetrics.stroke
    }

    /// A bar showing nothing yet.
    package init(markReadTitle: String, font: NSFont, ink: NSColor, surface: NSColor, edge: NSColor) {
        jump = NSButton(title: "", target: nil, action: nil)
        words = NSTextField(labelWithString: "")
        markRead = UnreadBarMarkReadButton(title: markReadTitle, font: font, ink: ink)
        content = UnreadSinceBarContent(words: words, jump: jump, markRead: markRead, surface: surface, edge: edge)
        super.init(frame: .zero)
        cornerRadius = Self.height / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        words.font = font
        words.textColor = ink
        words.lineBreakMode = .byTruncatingTail
        words.setAccessibilityElement(false)
        words.cell?.setAccessibilityElement(false)
        jump.isBordered = false
        jump.isTransparent = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        contentView = content
        identifier = Self.identifier
    }

    /// The bar's identifier: like the hover bar, its own `floating-controls` glass host (`fabric.design.<region>`,
    /// DESIGN.md 2.9.2, 5.5), floating over the rows outside the card's document view.
    package static let identifier = NSUserInterfaceItemIdentifier("fabric.design.floating-controls")

    /// Bars are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the localized unread count and starting time.
    package func show(text: String) {
        guard words.stringValue != text else {
            return
        }
        words.stringValue = text
        jump.setAccessibilityLabel(text)
        jump.cell?.setAccessibilityLabel(text)
        content.needsLayout = true
    }

}

/// The bar's Mark as Read: a borderless button in the glass label colour, which refuses the click that only brings an
/// inactive window forward, since the receipt it sends reaches other people (`FirstClick.swift`).
package final class UnreadBarMarkReadButton: NSButton {
    /// The label's own ink, which tints the hover and held faces.
    private let ink: NSColor
    /// The tracking area that hears the pointer enter and leave.
    private var tracking: NSTrackingArea?
    /// Whether the pointer is over the button (B-105: a visible hover face, with the label where it rests).
    package var hovered = false {
        didSet {
            if hovered != oldValue { needsDisplay = true }
        }
    }

    /// A button titled `title`.
    package init(title: String, font: NSFont, ink: NSColor) {
        self.ink = ink
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: font, .foregroundColor: ink])
        setAccessibilityLabel(title)
        cell?.setAccessibilityLabel(title)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The first click on an inactive window only brings it forward: Mark as Read sends a receipt.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The face reaches past the words by its padding on each side; the words keep their place.
    override package var fittingSize: NSSize {
        /// The words' own fitting size.
        let words = super.fittingSize
        return NSSize(width: words.width + 2 * TranscriptOverlayMetrics.unreadActionFacePadding, height: words.height)
    }

    /// Hears the pointer over the whole face while the window is key.
    override package func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    /// The pointer came over the button.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    /// The pointer left the button.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
    }

    /// A button taken out of the window forgets the pointer.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
    }

    /// The capsule face under the words: the label's ink at 12% under the pointer, 20% while held.
    override package func draw(_ dirtyRect: NSRect) {
        let held = cell?.isHighlighted == true
        if hovered || held {
            ink.withAlphaComponent(held ? 0.2 : 0.12).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        super.draw(dirtyRect)
    }
}

/// The bar's content: the words at the leading padding under their button, Mark as Read at the trailing padding.
private final class UnreadSinceBarContent: NSView {
    /// The words.
    private let words: NSTextField
    /// The button over the words.
    private let jump: NSButton
    /// Mark as Read.
    private let markRead: NSButton
    /// The card's surface, filling the bar so no row under it shows through (V2N-21).
    private let surface: NSColor
    /// The bar's 1 pt edge.
    private let edge: NSColor

    /// Content holding the words, their button and Mark as Read, on the card's surface inside a 1 pt edge.
    init(words: NSTextField, jump: NSButton, markRead: NSButton, surface: NSColor, edge: NSColor) {
        self.words = words
        self.jump = jump
        self.markRead = markRead
        self.surface = surface
        self.edge = edge
        super.init(frame: .zero)
        addSubview(words)
        addSubview(jump)
        addSubview(markRead)
    }

    /// Content views are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The bar is solid, as Slack's is: a row the person scrolls under it, or a tall row left drawn at a landing, is hidden
    /// behind it rather than printing through the glass across its words (V2N-21: the banner lay across a sender line).
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        surface.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let half = UnreadSinceBar.edgeWidth / 2
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: radius - half, yRadius: radius - half)
        outline.lineWidth = UnreadSinceBar.edgeWidth
        edge.setStroke()
        outline.stroke()
    }

    /// Lays the words out from the leading padding, vertically centred, and Mark as Read against the trailing padding;
    /// the words give way to Mark as Read, truncating at their tail.
    override func layout() {
        super.layout()
        let padding = UnreadSinceBar.padding
        let button = markRead.fittingSize
        let buttonWidth = button.width.rounded(.up)
        // The face's padding reaches past the trailing padding's words, so the words stay where they rest.
        let face = TranscriptOverlayMetrics.unreadActionFacePadding
        let inset = TranscriptOverlayMetrics.unreadActionFaceInset
        markRead.frame = NSRect(
            x: bounds.maxX - padding + face - buttonWidth, y: inset, width: buttonWidth, height: max(bounds.height - 2 * inset, button.height.rounded(.up)))
        let text = words.fittingSize
        let available = max(markRead.frame.minX + face - padding - padding, 0)
        let width = min(text.width.rounded(.up), available)
        words.frame = NSRect(x: padding - TranscriptOverlayMetrics.labelInset, y: ((bounds.height - text.height) / 2).rounded(), width: width, height: text.height.rounded(.up))
        jump.frame = NSRect(x: 0, y: 0, width: max(markRead.frame.minX - TranscriptOverlayMetrics.unreadActionGap, 0), height: bounds.height)
    }
}
