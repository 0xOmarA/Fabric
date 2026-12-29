public import AppKit

/// The card's reply field: the same box at rest and live (Slack's Threads view, the reference Slack, 2026-12-05). Its
/// sides are the card's content inset, where the avatars stand too (the host gives the face that inset), its top stands
/// `topGap` under the last reply, and `bottomGap` lies between it and the card's bottom row, in both states, so going
/// live only focuses the box and a longer draft grows it downward.
nonisolated package enum ThreadCardReplyMetrics {
    /// The space between the last reply's row and the field's top, in both states: the 8 px Slack's card footer pads
    /// above its message input.
    package static let topGap: CGFloat = 8
    /// The space between the field's bottom and the card's bottom row, in both states: the message box's own bottom
    /// inset, which holds its typing line and new-line hint while it is live and is empty at rest.
    package static let bottomGap: CGFloat = ComposerFieldMetrics.cardBottomInset
}

/// A thread-card row's heading, More link or reply slot. Message rows use the transcript's renderer.
package final class ThreadCardRowFace: ProgrammaticView {
    /// The heading's room name.
    private let title = NSTextField(labelWithString: "")
    /// The heading's participants.
    private let people = NSTextField(labelWithString: "")
    /// The conversation's glyph before the heading's name, in the name's ink.
    private let glyph = NSImageView()
    /// The action that opens the hidden replies.
    private let more = NSButton(title: "", target: nil, action: nil)
    private let moreHover = ControlHoverView(frame: .zero)
    /// The text roles for More share the context line's measured height.
    private let linkFont: NSFont
    /// The More link's semantic ink.
    private let linkInk: NSColor
    /// The native reply target used until a live editor arrives.
    private let rest: ThreadReplyRestButton
    /// A button exposes its control state as its value. Name the draft in the label.
    package func setReplyLabel(_ text: String) {
        rest.setAccessibilityLabel(text)
        rest.cell?.setAccessibilityLabel(text)
    }
    /// The box's look at rest, which the host gives (the message box as it rests), under the resting target and in the
    /// live editor's frame, shown while the row rests.
    package var restingLook: NSView? {
        didSet {
            guard restingLook !== oldValue else {
                return
            }
            oldValue?.removeFromSuperview()
            if let restingLook {
                restingLook.isHidden = rest.isHidden
                    addSubview(restingLook, positioned: .above, relativeTo: rest)
            }
            needsLayout = true
        }
    }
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
        moreHover.changed = { [weak self] inside, _ in
            guard let self, !more.isHidden else { return }
            showMoreTitle(more.attributedTitle.string, hovered: inside)
        }
        more.addSubview(moreHover)
        rest.isHidden = true
        addSubview(rest)
    }

    /// The host and its inner layout measure from the same edge.
    override package var isFlipped: Bool { usesFlippedCoordinates }

    /// Shows the card heading, with the conversation's `glyph` before its name when it has one, or its More link where
    /// those parts are present.
    package func showHeading(
        _ heading: (title: String, people: String)?, glyph image: NSImage? = nil,
        showsConversation: Bool = true, more caption: String?
    ) {
        title.stringValue = heading?.title ?? ""
        people.stringValue = heading?.people ?? ""
        title.isHidden = heading == nil || !showsConversation
        people.isHidden = heading == nil
        glyph.image = title.isHidden ? nil : image
        glyph.isHidden = glyph.image == nil
        if let caption {
            showMoreTitle(caption, hovered: moreHover.inside)
            more.setAccessibilityLabel(caption)
            more.cell?.setAccessibilityLabel(caption)
        }
        more.isHidden = caption == nil
        moreHover.enabled = caption != nil
        needsLayout = true
    }

    private func showMoreTitle(_ caption: String, hovered: Bool) {
        var attributes: [NSAttributedString.Key: Any] = [.font: linkFont, .foregroundColor: linkInk]
        if hovered { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        more.attributedTitle = NSAttributedString(string: caption, attributes: attributes)
    }

    override package func resetCursorRects() {
        super.resetCursorRects()
        if !more.isHidden { addCursorRect(more.frame, cursor: .pointingHand) }
    }

    /// Supplies what the app's native row accessibility target reads for a heading.
    package var spokenHeading: String? {
        people.isHidden ? nil : "\(title.stringValue), \(people.stringValue)"
    }

    /// Mounts the actual editor, its resting target, or an empty card spacer.
    package func showReply(_ live: NSView?, press: (() -> Void)? = nil) {
        if let editor, editor !== live, subviews.contains(where: { $0 === editor }) { editor.removeFromSuperview() }
        editor = live
        if let live, !subviews.contains(where: { $0 === live }) { addSubview(live) }
        rest.isHidden = live != nil || press == nil
        rest.onPress = press ?? {}
        restingLook?.isHidden = rest.isHidden
        needsLayout = true
    }

    /// Aligns the heading and reply box with the message columns and card edge.
    override package func layout() {
        super.layout()
        more.sizeToFit()
        more.frame.origin = CGPoint(x: linkLeading, y: (bounds.height - more.frame.height) / 2)
        moreHover.frame = more.bounds
        let field = Self.replyField(in: bounds, inset: fieldInset, flipped: isFlipped)
        rest.frame = field
        let box = CGRect(
            x: field.minX - editorInsets.left, y: field.minY - (isFlipped ? editorInsets.top : editorInsets.bottom),
            width: field.width + editorInsets.left + editorInsets.right, height: field.height + editorInsets.top + editorInsets.bottom)
        editor?.frame = box
        restingLook?.frame = box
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

/// The native target over the reply box at rest: it draws nothing over the host's resting look and takes the click or
/// VoiceOver's press that mounts the live editor.
package final class ThreadReplyRestButton: NSButton {
    /// The command that mounts and focuses the live editor.
    package var onPress: () -> Void = {}

    /// The target keeps its accessible name. The tools inside the box supply their own hints.
    package init(label: String) {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(pressed)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
    }

    /// The card builds the resting target from its localized copy.
    package required init?(coder: NSCoder) { nil }

    /// The host's resting look shows through.
    override package func draw(_ dirtyRect: NSRect) {}

    /// Makes the editor available without sending a reply.
    @objc private func pressed() { onPress() }
}
