public import AppKit

/// The card's reply field: the same box at rest and live (Slack's Threads view, `threads/028`). Its sides are the card's
/// content inset (the avatar column's edge, which the host gives the face), its top stands `topGap` under the last
/// reply, and `bottomGap` lies between it and the card's bottom edge, in both states, so going live only grows the box
/// downward.
nonisolated package enum ThreadCardReplyMetrics {
    /// The height of the field at rest: the message box's one-line height.
    package static let height: CGFloat = 44
    /// The space between the last reply's row and the field's top, in both states.
    package static let topGap: CGFloat = 4
    /// The space between the field's bottom and the card's bottom edge, in both states: the message box's own bottom
    /// inset, which holds its typing line and new-line hint while it is live and is empty at rest.
    package static let bottomGap: CGFloat = ComposerFieldMetrics.bottomInset
    /// The field's hairline uses the card's rule measure.
    static let border = ActivityCardGeometry.borderWidth
}

/// A thread-card row's heading, More link or reply slot. Message rows use the transcript's renderer.
package final class ThreadCardRowFace: NSView {
    /// The heading's room name.
    private let title = NSTextField(labelWithString: "")
    /// The heading's participants.
    private let people = NSTextField(labelWithString: "")
    /// The conversation's glyph before the heading's name, in the name's ink.
    private let glyph = NSImageView()
    /// The action that opens the hidden replies.
    private let more = NSButton(title: "", target: nil, action: nil)
    /// The text roles for More share the context line's measured height.
    private let linkFont: NSFont
    /// The More link's semantic ink.
    private let linkInk: NSColor
    /// The native reply target used until a live editor arrives.
    private let rest: ThreadReplyRestButton
    /// The mounted composer, while this row owns it.
    private weak var editor: NSView?
    /// The message text's leading edge, shared by the More link.
    private let linkLeading: CGFloat
    /// The card's content inset on each side, the avatar column's edge: the reply field's sides at rest and live.
    private let fieldInset: CGFloat
    /// The live editor's own space around its box (its side insets and the strip under it), so its box lands on the
    /// field's frame.
    private let editorInsets: NSEdgeInsets
    /// Matches the coordinate direction of the containing native table row.
    package var usesFlippedCoordinates = false {
        didSet { if usesFlippedCoordinates != oldValue { needsLayout = true } }
    }

    /// Opens the thread when More is pressed.
    package var onMore: () -> Void = {}

    /// Installs the part views with the title, context and input roles resolved by the host.
    package init(
        titleFont: NSFont, titleInk: NSColor, peopleFont: NSFont, peopleInk: NSColor,
        linkLeading: CGFloat, linkInk: NSColor, reply: ThreadReplyRestButton, fieldInset: CGFloat, editorInsets: NSEdgeInsets
    ) {
        self.linkLeading = linkLeading
        self.fieldInset = fieldInset
        self.editorInsets = editorInsets
        self.linkInk = linkInk
        linkFont = peopleFont
        rest = reply
        super.init(frame: .zero)
        title.font = titleFont
        title.textColor = titleInk
        people.font = peopleFont
        people.textColor = peopleInk
        for label in [title, people] {
            label.lineBreakMode = .byTruncatingTail
            label.isHidden = true
            label.setAccessibilityElement(false)
            label.cell?.setAccessibilityElement(false)
            addSubview(label)
        }
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = titleInk
        glyph.isHidden = true
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        more.isBordered = false
        more.target = self
        more.action = #selector(openMore)
        more.isHidden = true
        addSubview(more)
        rest.isHidden = true
        addSubview(rest)
    }

    /// Card rows are configured by their current virtualized part.
    package required init?(coder: NSCoder) { nil }

    /// The host and its inner layout measure from the same edge.
    override package var isFlipped: Bool { usesFlippedCoordinates }

    /// Shows the card heading, with the conversation's `glyph` before its name when it has one, or its More link where
    /// those parts are present.
    package func showHeading(_ heading: (title: String, people: String)?, glyph image: NSImage? = nil, more caption: String?) {
        title.stringValue = heading?.title ?? ""
        people.stringValue = heading?.people ?? ""
        title.isHidden = heading == nil
        people.isHidden = heading == nil
        glyph.image = heading == nil ? nil : image
        glyph.isHidden = glyph.image == nil
        if let caption {
            more.attributedTitle = NSAttributedString(string: caption, attributes: [.font: linkFont, .foregroundColor: linkInk])
            more.setAccessibilityLabel(caption)
            more.cell?.setAccessibilityLabel(caption)
        }
        more.isHidden = caption == nil
        needsLayout = true
    }

    /// Supplies what the app's native row accessibility target reads for a heading.
    package var spokenHeading: String? {
        title.isHidden ? nil : "\(title.stringValue), \(people.stringValue)"
    }

    /// Mounts the actual editor, its resting target, or an empty card spacer.
    package func showReply(_ live: NSView?, press: (() -> Void)? = nil) {
        if let editor, editor !== live, subviews.contains(where: { $0 === editor }) { editor.removeFromSuperview() }
        editor = live
        if let live, !subviews.contains(where: { $0 === live }) { addSubview(live) }
        rest.isHidden = live != nil || press == nil
        rest.onPress = press ?? {}
        needsLayout = true
    }

    /// Aligns the heading and reply box with the message columns and card edge.
    override package func layout() {
        super.layout()
        more.sizeToFit()
        more.frame.origin = CGPoint(x: linkLeading, y: (bounds.height - more.frame.height) / 2)
        let field = Self.replyField(in: bounds, inset: fieldInset, flipped: isFlipped)
        rest.frame = field
        editor?.frame = CGRect(
            x: field.minX - editorInsets.left, y: field.minY - (isFlipped ? editorInsets.top : editorInsets.bottom),
            width: field.width + editorInsets.left + editorInsets.right, height: field.height + editorInsets.top + editorInsets.bottom)
        let heading = ActivityCardGeometry.threadHeading(in: bounds, flipped: isFlipped, glyph: !glyph.isHidden)
        title.frame = heading.title
        people.frame = heading.people
        glyph.frame = heading.glyph
    }

    /// The reply field's frame in a reply row of `bounds`: `inset` from each side, `topGap` under the row's top and
    /// `bottomGap` over its bottom, whatever the state.
    package static func replyField(in bounds: CGRect, inset: CGFloat, flipped: Bool) -> CGRect {
        let height = max(bounds.height - ThreadCardReplyMetrics.topGap - ThreadCardReplyMetrics.bottomGap, 0)
        let y = flipped ? bounds.minY + ThreadCardReplyMetrics.topGap : bounds.minY + ThreadCardReplyMetrics.bottomGap
        return CGRect(x: bounds.minX + inset, y: y, width: max(bounds.width - 2 * inset, 0), height: height)
    }

    /// Lets blank space reach the containing native row while the controls still receive their own clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// Routes this native link to the active thread.
    @objc private func openMore() { onMore() }
}

/// A native reply button that shows the composer outline and its placeholder at rest.
package final class ThreadReplyRestButton: NSButton {
    /// The command that mounts and focuses the live editor.
    package var onPress: () -> Void = {}
    /// The composer role applied to the placeholder.
    private let words: NSAttributedString
    /// The composer bezel radius.
    private let radius: CGFloat
    /// The composer hairline colour.
    private let edge: NSColor

    /// Supplies the same appearance and accessible label as the active composer.
    package init(placeholder: String, font: NSFont, ink: NSColor, label: String, radius: CGFloat, edge: NSColor) {
        words = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: ink])
        self.radius = radius
        self.edge = edge
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(pressed)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        toolTip = label
    }

    /// The card builds the resting target from its localized copy.
    package required init?(coder: NSCoder) { nil }

    /// Keeps the placeholder on the left and the hairline wholly inside the target.
    override package func draw(_ dirtyRect: NSRect) {
        let line = ThreadCardReplyMetrics.border
        let box = bounds.insetBy(dx: line / 2, dy: line / 2)
        let shape = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        edge.setStroke()
        shape.lineWidth = line
        shape.stroke()
        // "Reply…" stands where the live box puts its placeholder: the editor's inset plus AppKit's label inset.
        words.draw(at: CGPoint(x: ComposerFieldMetrics.textInset + ComposerFieldMetrics.placeholderInset, y: (bounds.height - words.size().height) / 2))
    }

    /// Makes the editor available without sending a reply.
    @objc private func pressed() { onPress() }
}
