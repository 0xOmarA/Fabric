public import AppKit

/// The one card every message result of the search results page is drawn with (C64).
///
/// The host supplies the message as one view (the conversation's row: picture, name, text, files); the card puts the
/// conversation after the sender's name, the date at the trailing edge of the name line, the count pills under the
/// text and "Show more" under a folded message, as Slack's result card does. It takes the clicks and draws the hover and
/// the chosen state, so no result differs from another in padding, size or place.
///
/// ```swift
/// let card = SearchResultCardView(metrics: metrics, parts: parts)
/// card.showContext(glyph: hash, text: "design", badges: [])
/// card.showMessage(row, height: 64, foldX: 56, folded: true)
/// ```
@MainActor
open class SearchResultCardView: FlippedProgrammaticView {
    /// The card's measures, from the host's tokens.
    package struct Metrics {
        /// The message view's top inset.
        let messageTop: CGFloat
        /// The message view's leading inset.
        let messageLeading: CGFloat
        /// The message view's trailing inset.
        let messageTrailing: CGFloat
        /// The space between the sender's name and the conversation.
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
        /// The date's trailing inset.
        let dateTrailing: CGFloat
        /// The space between the end of the message's text and the pills.
        let pillsTop: CGFloat
        let pillsHeight: CGFloat
        /// The space under the message's text, the pills or Show more.
        let bottom: CGFloat
        /// The space the message view keeps under its text.
        let messageBottom: CGFloat
        /// The padding a label keeps round its words, which its frame reaches past the ink by.
        let labelPadding: CGFloat
        /// The hover actions' inset from the card's top and trailing edges.
        let actionsInset: CGFloat
        /// Leave room for the hover buttons before the pointer enters.
        let actionSpace: CGFloat

        /// Measures from the host's tokens.
        package init(
            messageTop: CGFloat, messageLeading: CGFloat, messageTrailing: CGFloat, contextGap: CGFloat, glyphSide: CGFloat, glyphGap: CGFloat,
            badgeGap: CGFloat, badgeInset: CGFloat, labelHeight: CGFloat, dateTrailing: CGFloat, pillsTop: CGFloat, pillsHeight: CGFloat,
            bottom: CGFloat, messageBottom: CGFloat, labelPadding: CGFloat, actionsInset: CGFloat = 0, actionCount: Int = 0
        ) {
            self.messageTop = messageTop
            self.messageLeading = messageLeading
            self.messageTrailing = messageTrailing
            self.contextGap = contextGap
            self.glyphSide = glyphSide
            self.glyphGap = glyphGap
            self.badgeGap = badgeGap
            self.badgeInset = badgeInset
            self.labelHeight = labelHeight
            self.dateTrailing = dateTrailing
            self.pillsTop = pillsTop
            self.pillsHeight = pillsHeight
            self.bottom = bottom
            self.messageBottom = messageBottom
            self.labelPadding = labelPadding
            self.actionsInset = actionsInset
            actionSpace = actionCount > 0 ? RowActionsBarMetrics.box(buttons: actionCount, inRow: .zero).width + actionsInset + 10 : 0
        }
    }

    /// The parts the host makes in its type and colours.
    package struct Parts {
        /// The surface, its hover and its chosen outline.
        let plate: SearchResultPlateView
        /// The conversation's mark.
        let glyph: NSImageView
        /// The conversation's name, direct message context or thread.
        let context: NSTextField
        /// The badges after it ("On Server", "Left"), shown when they have words.
        let badges: [NSTextField]
        /// The date at the trailing edge of the name line.
        let date: NSTextField
        /// The count pills under the text.
        let pills: SearchResultPillsView
        /// "Show more" while the message is folded.
        let fold: SearchResultLinkButton
        /// Make the card's actions on first hover. Most results never need buttons.
        let makeActions: (@MainActor (SearchResultCardView) -> RowActionsBar)?

        /// Parts made by the host.
        package init(
            plate: SearchResultPlateView, glyph: NSImageView, context: NSTextField, badges: [NSTextField], date: NSTextField,
            pills: SearchResultPillsView, fold: SearchResultLinkButton,
            makeActions: (@MainActor (SearchResultCardView) -> RowActionsBar)? = nil
        ) {
            self.plate = plate
            self.glyph = glyph
            self.context = context
            self.badges = badges
            self.date = date
            self.pills = pills
            self.fold = fold
            self.makeActions = makeActions
        }
    }

    /// The card's measures.
    private let metrics: Metrics
    /// The parts placed.
    private let parts: Parts
    private var contextLabels: [(text: String, width: CGFloat)] = []
    /// The message row's name, sender identity and security indicators before truncation.
    package var senderWidth: CGFloat = 0
    /// Once built the same controls follow every hover and resize of this card.
    private var actions: RowActionsBar?
    /// Words before the conversation's mark ("Thread in"), in the conversation's font and ink.
    private let lead = NSTextField(labelWithString: "")
    /// The message's view, once given.
    package private(set) var message: NSView?
    private var messageHeight: CGFloat = 0
    /// Where Show more starts: the message text's leading edge.
    private var foldX: CGFloat = 0
    /// Whether the message is folded, so Show more shows.
    package private(set) var folded = false
    /// Where the sender's name ends and its baseline, in the message view, once it is laid out; nil puts the
    /// conversation at the message's leading edge.
    package var nameLine: () -> (end: CGFloat, baseline: CGFloat)? = { nil }
    /// Where Show more's words would start after the folded text's last line, that line's baseline and the text's end,
    /// in the message view; Show more follows the text there, as Slack's does, when it fits, and takes its own line otherwise.
    package var foldAfter: (x: CGFloat, baseline: CGFloat, end: CGFloat)?
    /// Told when Show more is pressed.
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
            guard chosen != oldValue else { return }
            updatePlate()
            setAccessibilitySelected(chosen)
        }
    }
    /// Keep the press feedback until the corresponding conversation is on screen.
    package var opening = false {
        didSet { if opening != oldValue { updatePlate() } }
    }
    /// Whether the pointer is over it.
    package var hovered = false {
        didSet { if hovered != oldValue { updatePlate() } }
    }

    /// A card of `parts`, measured by `metrics`.
    package init(metrics: Metrics, parts: Parts) {
        self.metrics = metrics
        self.parts = parts
        super.init(frame: .zero)
        addSubview(parts.plate)
        for part in [parts.glyph, parts.context, parts.date, parts.pills] + parts.badges as [NSView] {
            addSubview(part)
        }
        lead.isHidden = true
        lead.setAccessibilityElement(false)
        addSubview(lead)
        parts.fold.isHidden = true
        parts.fold.target = self
        parts.fold.action = #selector(foldPressed(_:))
        addSubview(parts.fold)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    /// Shows the conversation line: `lead`'s words, its mark, its words and the badges that have words.
    package func showContext(lead words: String = "", glyph: NSImage?, text: String, badges: [String], shorter: [String] = []) {
        lead.stringValue = words
        lead.font = parts.context.font
        lead.textColor = parts.context.textColor
        lead.isHidden = words.isEmpty
        parts.glyph.image = glyph
        contextLabels = ([text] + shorter).map { name in
            parts.context.stringValue = name
            return (name, ceil(parts.context.fittingSize.width))
        }
        parts.context.stringValue = text
        for (index, badge) in parts.badges.enumerated() {
            let words = index < badges.count ? badges[index] : ""
            badge.stringValue = words
            badge.isHidden = words.isEmpty
        }
        needsLayout = true
    }

    /// Shows the date at the trailing edge of the name line, `help` (the full date) under the pointer as Slack's says it.
    package func showDate(_ date: String, help: String? = nil) {
        parts.date.stringValue = date
        parts.date.toolTip = help
        needsLayout = true
    }

    /// The date's frame in the card, its words and its help tag.
    package var shownDate: (frame: CGRect, words: String, help: String?) {
        (parts.date.frame, parts.date.stringValue, parts.date.toolTip)
    }

    /// Shows the count pills under the text; none hides the row.
    package func showPills(_ pills: [SearchResultPill]) {
        parts.pills.pills = pills
        parts.pills.isHidden = pills.isEmpty
        needsLayout = true
    }

    /// Shows `view` as the message, `height` tall, with Show more under it at `foldX` while `folded`.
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

    /// Show more's frame after the last line of the folded text, when it fits there.
    private var inlineFold: CGRect? {
        guard folded, let after = foldAfter else { return nil }
        let size = parts.fold.intrinsicContentSize
        guard after.x + size.width <= after.end else { return nil }
        return CGRect(x: metrics.messageLeading + after.x, y: metrics.messageTop + after.baseline - parts.fold.baselineFromTop, width: size.width, height: size.height)
    }

    private var textBottom: CGFloat {
        metrics.messageTop + messageHeight - metrics.messageBottom
    }

    private var afterMessage: CGFloat {
        textBottom + (folded && inlineFold == nil ? parts.fold.intrinsicContentSize.height : 0)
    }

    private var badgeWidth: CGFloat {
        parts.badges.filter { !$0.isHidden }.reduce(CGFloat.zero) { $0 + metrics.badgeGap + ceil($1.fittingSize.width) + metrics.badgeInset }
    }

    /// Reserve the sender's actual ink before choosing the line, including when the
    /// card is measured before its first layout or the preview is being resized.
    private func dateBelow(at width: CGFloat) -> Bool {
        guard !parts.date.stringValue.isEmpty else { return false }
        let available = width - max(metrics.actionSpace, metrics.dateTrailing)
        guard available >= 390 else { return true }
        let mark = parts.glyph.image == nil ? 0 : metrics.glyphSide + metrics.glyphGap
        let prefix = lead.isHidden ? 0 : ceil(lead.fittingSize.width) + metrics.glyphGap
        let name = metrics.messageLeading + foldX + senderWidth
        let room = prefix + mark + min(contextLabels.last?.width ?? 0, 96) + badgeWidth
        return name + room + metrics.contextGap * 2 + ceil(parts.date.fittingSize.width) > available
    }

    /// The message, Show more while folded, and the metadata under it.
    package func height(at width: CGFloat) -> CGFloat {
        var bottom = afterMessage
        if dateBelow(at: width) { bottom += metrics.pillsTop + metrics.pillsHeight }
        if !parts.pills.isHidden { bottom += metrics.pillsTop + metrics.pillsHeight }
        return bottom + metrics.bottom
    }

    package var messageFrame: CGRect {
        CGRect(
            x: metrics.messageLeading, y: metrics.messageTop, width: max(bounds.width - metrics.messageLeading - metrics.messageTrailing, 0),
            height: messageHeight)
    }

    /// Show more's frame while folded, nil while whole.
    package var foldFrame: CGRect? {
        folded ? parts.fold.frame : nil
    }

    /// Places the message, the conversation after the name, the date, Show more and the pills.
    override public func layout() {
        super.layout()
        parts.plate.frame = bounds
        let frame = messageFrame
        message?.frame = frame
        message?.layoutSubtreeIfNeeded()
        let line = nameLine()
        let font = parts.context.font ?? NSFont.systemFont(ofSize: 13)
        let dateBelow = dateBelow(at: bounds.width)
        // When the sender shares a narrow line with hover actions, give the
        // distinguishing address the space beside the date instead.
        let footer = afterMessage + metrics.pillsTop + (metrics.pillsHeight - metrics.labelHeight) / 2
        let baseline = dateBelow ? footer + font.ascender : frame.minY + (line?.baseline ?? 0)
        let top = ((baseline - font.ascender) * 2).rounded() / 2
        var x = frame.minX + (dateBelow ? foldX : (line?.end ?? foldX) + metrics.contextGap)
        let end = bounds.width - (dateBelow ? metrics.dateTrailing : max(metrics.dateTrailing, metrics.actionSpace))
        let dateWidth = ceil(parts.date.fittingSize.width)
        let dateFont = parts.date.font ?? font
        parts.date.frame = CGRect(
            x: end - dateWidth + metrics.labelPadding, y: ((baseline - dateFont.ascender) * 2).rounded() / 2, width: dateWidth, height: metrics.labelHeight)
        if !lead.isHidden {
            lead.frame = CGRect(x: x - metrics.labelPadding, y: top, width: ceil(lead.fittingSize.width), height: metrics.labelHeight)
            x = lead.frame.maxX - metrics.labelPadding + metrics.glyphGap
        }
        if parts.glyph.image != nil {
            parts.glyph.isHidden = false
            parts.glyph.frame = CGRect(x: x, y: (baseline - font.capHeight / 2 - metrics.glyphSide / 2).rounded(), width: metrics.glyphSide, height: metrics.glyphSide)
            x = parts.glyph.frame.maxX + metrics.glyphGap
        } else {
            parts.glyph.isHidden = true
        }
        let limit = parts.date.frame.minX - metrics.contextGap - badgeWidth
        let available = max(limit - x, 0)
        let shown = contextLabels.first { $0.width <= available } ?? contextLabels.last
        if let shown, parts.context.stringValue != shown.text { parts.context.stringValue = shown.text }
        parts.context.frame = CGRect(x: x - metrics.labelPadding, y: top, width: min(shown?.width ?? 0, available), height: metrics.labelHeight)
        var badgeX = parts.context.frame.maxX + metrics.badgeGap
        for badge in parts.badges where !badge.isHidden {
            let width = ceil(badge.fittingSize.width) + metrics.badgeInset
            badge.frame = CGRect(x: badgeX, y: top, width: width, height: metrics.labelHeight)
            badgeX = badge.frame.maxX + metrics.badgeGap
        }
        var below = textBottom
        if let inline = inlineFold {
            parts.fold.frame = inline
        } else if folded {
            let size = parts.fold.intrinsicContentSize
            parts.fold.frame = CGRect(x: frame.minX + foldX, y: below, width: min(size.width, max(bounds.width - foldX, 0)), height: size.height)
            below = parts.fold.frame.maxY
        }
        if dateBelow {
            parts.date.frame.origin.y = footer
            below += metrics.pillsTop + metrics.pillsHeight
        }
        if !parts.pills.isHidden {
            let trailing = bounds.width - metrics.messageTrailing
            let width = min(parts.pills.intrinsicContentSize.width, max(trailing - frame.minX - foldX, 0))
            parts.pills.frame = CGRect(x: frame.minX + foldX, y: below + metrics.pillsTop, width: width, height: metrics.pillsHeight)
        }
        if let actions { place(actions) }
    }

    /// Make the buttons hittable as soon as the pointer enters, before the next layout.
    private func place(_ bar: RowActionsBar) {
        let box = RowActionsBarMetrics.box(buttons: bar.buttons.count, inRow: .zero)
        let placed = CGRect(
            x: bounds.width - metrics.actionsInset - box.width, y: metrics.actionsInset, width: box.width, height: box.height)
        bar.frame = RowActionsBarMetrics.frame(around: placed)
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
        if let actions, !actions.isHidden, let hit = actions.hitTest(local) {
            return hit
        }
        if let button = parts.pills.hitTest(local) { return button }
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
        parts.plate.state = press.pressed || opening ? .pressed : chosen ? .selected : hovered ? .hovered : .resting
        if !hovered { actions?.isHidden = true }
    }

    package func nearActions(at point: CGPoint) -> Bool {
        convert(point, from: nil).x >= bounds.width - metrics.actionSpace
    }

    package func offerActions() {
        guard hovered else { return }
        if actions == nil, let bar = parts.makeActions?(self) {
            actions = bar
            addSubview(bar)
            place(bar)
        }
        actions?.isHidden = false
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
