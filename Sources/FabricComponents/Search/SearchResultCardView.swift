public import AppKit

/// The one card every message result of the search results page is drawn with (C64; the owner's report of 2026-11-24:
/// two cards on one screen were drawn two ways, and three of them had a time and no day).
///
/// Top to bottom: the plate; the conversation line (its mark, the conversation's name or "Thread in …", and its
/// badges); the message as its conversation draws it, which the host supplies as one view of a given height (the
/// sender's picture, name and date, the text, files and replies, always in the same places because one row draws
/// them); and "Show More" under it while the message is folded. The host supplies the parts in its type and colours;
/// the card places them, takes the clicks and draws the hover and the chosen state, so no result differs from another
/// in padding, size or place. It is open only so the results page can keep its result and row on it; a subclass
/// fills it and draws nothing of its own.
///
/// ```swift
/// let card = SearchResultCardView(metrics: metrics, parts: parts)
/// card.showContext(glyph: lock, text: "Thread in #design", badges: [])
/// card.showMessage(row, height: 64, foldX: 56, folded: true)
/// card.unfold = { card.showMessage(row, height: 120, foldX: 56, folded: false) }
/// ```
@MainActor
open class SearchResultCardView: NSView {
    /// The card's measures, from the host's tokens.
    package struct Metrics {
        /// The space above the conversation line.
        let top: CGFloat
        /// The conversation line's leading inset.
        let side: CGFloat
        /// The conversation line's height.
        let contextLine: CGFloat
        /// The space between the conversation line and the message.
        let contextGap: CGFloat
        /// The conversation mark's side.
        let glyphSide: CGFloat
        /// The space after the conversation mark.
        let glyphGap: CGFloat
        /// The space before each badge.
        let badgeGap: CGFloat
        /// A badge's width beyond its words.
        let badgeInset: CGFloat
        /// The height of the line's words and badges.
        let labelHeight: CGFloat
        /// The space under the message, or under Show More.
        let bottom: CGFloat

        /// Measures from the host's tokens.
        package init(
            top: CGFloat, side: CGFloat, contextLine: CGFloat, contextGap: CGFloat, glyphSide: CGFloat, glyphGap: CGFloat, badgeGap: CGFloat,
            badgeInset: CGFloat, labelHeight: CGFloat, bottom: CGFloat
        ) {
            self.top = top
            self.side = side
            self.contextLine = contextLine
            self.contextGap = contextGap
            self.glyphSide = glyphSide
            self.glyphGap = glyphGap
            self.badgeGap = badgeGap
            self.badgeInset = badgeInset
            self.labelHeight = labelHeight
            self.bottom = bottom
        }
    }

    /// The parts the host makes in its type and colours.
    package struct Parts {
        /// The surface, its hover and its chosen outline.
        let plate: SearchResultPlateView
        /// The conversation's mark.
        let glyph: NSImageView
        /// The conversation's name or "Thread in …".
        let context: NSTextField
        /// The badges after it ("On Server", "Left"), shown when they have words.
        let badges: [NSTextField]
        /// "Show More" while the message is folded.
        let fold: SearchResultLinkButton

        /// Parts made by the host.
        package init(plate: SearchResultPlateView, glyph: NSImageView, context: NSTextField, badges: [NSTextField], fold: SearchResultLinkButton) {
            self.plate = plate
            self.glyph = glyph
            self.context = context
            self.badges = badges
            self.fold = fold
        }
    }

    /// The card's measures.
    private let metrics: Metrics
    /// The parts placed.
    private let parts: Parts
    /// The message's view, once given.
    package private(set) var message: NSView?
    /// The message's height.
    private var messageHeight: CGFloat = 0
    /// Where Show More starts: the message text's leading edge.
    private var foldX: CGFloat = 0
    /// Whether the message is folded, so Show More shows.
    package private(set) var folded = false
    /// Told when Show More is pressed.
    package var unfold: () -> Void = {}
    /// Told a click on the card and its count (a double click opens it).
    package var clicked: (Int) -> Void = { _ in }
    /// The view of the message that takes a press at a point in the message's coordinates (a link or a pill), or nil
    /// when the card takes it (it chooses the result).
    package var messagePress: (CGPoint) -> NSView? = { _ in nil }
    /// What VoiceOver reads for the card.
    package var speech: () -> String = { "" }
    /// Whether the card is chosen: drawn so, and the selected cell for VoiceOver and every assistive application.
    package var chosen = false {
        didSet {
            updatePlate()
            setAccessibilitySelected(chosen)
        }
    }
    /// Whether the pointer is over it.
    package var hovered = false {
        didSet { updatePlate() }
    }

    /// A card of `parts`, measured by `metrics`.
    package init(metrics: Metrics, parts: Parts) {
        self.metrics = metrics
        self.parts = parts
        super.init(frame: .zero)
        addSubview(parts.plate)
        for part in [parts.glyph, parts.context] + parts.badges as [NSView] {
            addSubview(part)
        }
        parts.fold.isHidden = true
        parts.fold.target = self
        parts.fold.action = #selector(foldPressed(_:))
        addSubview(parts.fold)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    /// Cards are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Shows the conversation line: its mark, its words and the badges that have words.
    package func showContext(glyph: NSImage?, text: String, badges: [String]) {
        parts.glyph.image = glyph
        parts.context.stringValue = text
        for (index, badge) in parts.badges.enumerated() {
            let words = index < badges.count ? badges[index] : ""
            badge.stringValue = words
            badge.isHidden = words.isEmpty
        }
        needsLayout = true
    }

    /// Shows `view` as the message, `height` tall, with Show More under it at `foldX` while `folded`.
    package func showMessage(_ view: NSView?, height: CGFloat, foldX: CGFloat, folded: Bool) {
        if message !== view {
            message?.removeFromSuperview()
            if let view {
                addSubview(view, positioned: .below, relativeTo: parts.fold)
            }
            message = view
        }
        messageHeight = view == nil ? 0 : height
        self.foldX = foldX
        self.folded = view != nil && folded
        parts.fold.isHidden = !self.folded
        needsLayout = true
    }

    /// The top of the message in the card.
    private var messageTop: CGFloat {
        metrics.top + metrics.contextLine + metrics.contextGap
    }

    /// The card's height: the line, the message, Show More while folded and the space under them.
    package var height: CGFloat {
        messageTop + messageHeight + (folded ? parts.fold.intrinsicContentSize.height : 0) + metrics.bottom
    }

    /// The message's frame in the card.
    package var messageFrame: CGRect {
        CGRect(x: 0, y: messageTop, width: bounds.width, height: messageHeight)
    }

    /// Show More's frame while folded, nil while whole.
    package var foldFrame: CGRect? {
        folded ? parts.fold.frame : nil
    }

    /// Places the line, the message and Show More.
    override public func layout() {
        super.layout()
        parts.plate.frame = bounds
        let top = metrics.top
        parts.glyph.frame = CGRect(x: metrics.side, y: top + 1, width: metrics.glyphSide, height: metrics.glyphSide)
        let x = metrics.side + metrics.glyphSide + metrics.glyphGap
        let end = bounds.width - metrics.side
        let contextWidth = min(ceil(parts.context.fittingSize.width), max(end - x, 0))
        parts.context.frame = CGRect(x: x, y: top, width: contextWidth, height: metrics.labelHeight)
        var badgeX = parts.context.frame.maxX + metrics.badgeGap
        for badge in parts.badges where !badge.isHidden {
            let width = ceil(badge.fittingSize.width) + metrics.badgeInset
            badge.frame = CGRect(x: badgeX, y: top, width: width, height: metrics.labelHeight)
            badgeX = badge.frame.maxX + metrics.badgeGap
        }
        message?.frame = messageFrame
        message?.layoutSubtreeIfNeeded()
        if folded {
            let size = parts.fold.intrinsicContentSize
            parts.fold.frame = CGRect(x: foldX, y: messageFrame.maxY, width: min(size.width, max(bounds.width - foldX, 0)), height: size.height)
        }
    }

    /// Show More opens the whole message in place.
    @objc private func foldPressed(_ sender: Any?) {
        unfold()
    }

    /// A press on a link or pill of the message goes to it, Show More takes its own, and every other press is the
    /// card's. The point is in the superview's coordinates, and every view of the page is flipped.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else {
            return nil
        }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if let message, message.frame.contains(local), let view = messagePress(CGPoint(x: local.x - message.frame.minX, y: local.y - message.frame.minY)) {
            return view
        }
        if folded, parts.fold.frame.contains(local) {
            return parts.fold
        }
        return self
    }

    /// The pointer's press: a click acts on its release inside the card, never on the press (B-124).
    private var press = ClickRelease()

    /// The plate shows a held press over the chosen outline, and the chosen outline over the hover.
    private func updatePlate() {
        parts.plate.state = press.pressed ? .pressed : chosen ? .selected : hovered ? .hovered : .resting
    }

    /// What VoiceOver reads.
    override public func accessibilityLabel() -> String? {
        speech()
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// The click that only brings the app forward does nothing.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// A press shows the pressed face and does nothing else yet: the release acts (B-124).
    override public func mouseDown(with event: NSEvent) {
        press.press(inside: contains(event))
        updatePlate()
    }

    /// Dragging out of the card cancels the press, even if the pointer comes back before the release.
    override public func mouseDragged(with event: NSEvent) {
        guard press.pressed, !contains(event) else { return }
        press.press(inside: false)
        updatePlate()
    }

    /// A release inside the card after a press on it chooses the card, however long the press was held; the second
    /// release of a double click opens it.
    override public func mouseUp(with event: NSEvent) {
        let acts = press.release(inside: contains(event))
        updatePlate()
        if acts { clicked(event.clickCount) }
    }

    /// Whether `event` lies over the card.
    private func contains(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// The pointing hand over the card.
    override public func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// VoiceOver's press chooses the card.
    override public func accessibilityPerformPress() -> Bool {
        clicked(1)
        return true
    }
}
