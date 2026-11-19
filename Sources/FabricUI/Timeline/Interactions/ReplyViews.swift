package import AppKit
package import FabricPresentation
internal import FabricCore
internal import FabricStrings
package import FabricSync

/// A rich reply's context in its name row (DESIGN.md C52, Slack's "replied to"): `arrowshape.turn.up.left` at 11 pt and
/// "replied to Ava Chen" in 12.5 pt `metaText`, the name in Semibold body ink. It is part of the reply's button that
/// scrolls to the original.
package final class ReplyContextView: NSView {
    /// The words shown.
    private(set) var words: ReplyQuoteText?
    /// Where a click goes.
    package var onActivate: () -> Void = {}

    /// An empty context.
    package init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        click.acts = { [weak self] in self?.words?.opensOriginal == true }
        click.attach(to: self)
    }

    /// The pointing hand where a click reaches it while it leads to the original, and the click on release.
    package let click = RowClickTarget()

    /// Tracks the pointer for its shape.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `words`.
    package func show(_ words: ReplyQuoteText?) {
        guard words != self.words else {
            return
        }
        self.words = words
        isHidden = words == nil
        needsDisplay = true
    }

    /// The width the context needs.
    package var fittingWidth: CGFloat {
        guard let words else {
            return 0
        }
        return ceil(Self.symbolSide + 4 + Self.attributed(words).size().width)
    }

    /// The symbol's side.
    static let symbolSide: CGFloat = 13

    /// The context's attributed words: the name in Semibold body ink.
    static func attributed(_ words: ReplyQuoteText) -> NSAttributedString {
        let text = words.context
        let result = NSMutableAttributedString(
            string: text, attributes: [.font: FabricFont.font(.replyContext), .foregroundColor: FabricColor.color(.metaText)])
        if let name = words.name?.revealForDisplay(), let range = text.range(of: name, options: .backwards) {
            result.addAttributes(
                [.font: FabricFont.font(size: 12.5, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.bodyText)],
                range: NSRange(range, in: text))
        }
        return result
    }

    /// The symbol and the words, centred on the name row, from the leading edge (the right one in a right-to-left
    /// language).
    override package func draw(_ dirtyRect: NSRect) {
        guard let words else {
            return
        }
        let mirror = LayoutMirror(self)
        let text = Self.attributed(words)
        let size = text.size()
        if let image = FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, 11)) {
            let tinted = InteractionInk.tinted(image, FabricColor.color(.metaText))
            let symbolSize = tinted.size
            tinted.draw(in: mirror(CGRect(x: 0, y: (bounds.height - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height)))
        }
        text.draw(at: CGPoint(x: mirror.x(Self.symbolSide + 4, width: size.width), y: (bounds.height - size.height) / 2))
    }

    /// A press on it: it takes the click rather than the row under it.
    override package func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
    }

    /// A release over it after a press on it opens the original; one dragged off does nothing.
    override package func mouseUp(with event: NSEvent) {
        click.release(event, in: self, perform: onActivate)
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A rich reply's one-line quote under the name row (DESIGN.md C52): a 4 pt `quoteBar`, an 8 pt gap and the original's
/// first line in 13/18 `metaText`, tail-truncated; a state's sentence in italic with its symbol.
package final class ReplyQuoteView: NSView {
    /// The words shown.
    private(set) var words: ReplyQuoteText?
    /// Where a click goes.
    package var onActivate: () -> Void = {}

    /// An empty quote.
    package init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        click.acts = { [weak self] in self?.words?.opensOriginal == true }
        click.attach(to: self)
    }

    /// The pointing hand where a click reaches it while it leads to the original, and the click on release.
    package let click = RowClickTarget()

    /// Tracks the pointer for its shape.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override package var isFlipped: Bool {
        true
    }

    /// The quoted line (tests read it back).
    package var shownLine: String? {
        words?.line
    }

    /// Shows `words`.
    package func show(_ words: ReplyQuoteText?) {
        guard words != self.words else {
            return
        }
        self.words = words
        isHidden = words == nil
        needsDisplay = true
    }

    /// The bar, the symbol and the line, from the leading edge (the right one in a right-to-left language).
    override package func draw(_ dirtyRect: NSRect) {
        guard let words else {
            return
        }
        let mirror = LayoutMirror(self)
        let bar = MetricToken.quoteBar.numbers[0]
        FabricColor.color(.quoteBar).setFill()
        NSBezierPath(roundedRect: mirror(CGRect(x: 0, y: 0, width: bar, height: bounds.height)), xRadius: bar / 2, yRadius: bar / 2).fill()
        var x = bar + FabricMetric[.quoteBarGap]
        let colour = FabricColor.color(.metaText)
        if let symbol = words.symbol, let image = FabricSymbol.image(SymbolUse(symbol, 11)) {
            let tinted = InteractionInk.tinted(image, colour)
            tinted.draw(in: mirror(CGRect(x: x, y: (bounds.height - tinted.size.height) / 2, width: tinted.size.width, height: tinted.size.height)))
            x += tinted.size.width + 4
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = mirror.rightToLeft ? .right : .natural
        var font = FabricFont.font(.replyQuote)
        if words.style == .state {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour, .paragraphStyle: paragraph]
        let height = (words.line as NSString).size(withAttributes: attributes).height
        (words.line as NSString).draw(
            with: mirror(CGRect(x: x, y: (bounds.height - height) / 2, width: max(bounds.width - x, 0), height: height)),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    /// A press on it: it takes the click rather than the row under it.
    override package func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
    }

    /// A release over it after a press on it opens the original; one dragged off does nothing.
    override package func mouseUp(with event: NSEvent) {
        click.release(event, in: self, perform: onActivate)
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The replies bar under a thread root (DESIGN.md C53, Slack's thread summary, `threads/017`): up to three 24 pt repliers
/// 4 pt apart at the text column, 8 pt on the count in 13 pt Bold `link` and 8 pt on "Last reply today at 9:46 AM" (or the
/// reply's age) in 13 pt `metaText`, all one button that opens the thread card.
/// The hover fill extends around the content with a `hairline` edge and "View thread ›" at its trailing end.
package final class RepliesBarView: NSView, PointerFollowing {
    /// Where a click goes.
    package var onActivate: () -> Void = {}
    /// The count's words (tests read them back).
    package private(set) var countText = ""
    /// The last reply's words.
    package private(set) var lastReplyText = ""
    /// Whether the thread has replies the user has not read in a thread they follow or that mention them: a dot before
    /// the count, the mention ink for a mention, and the count says how many are new ("3 new replies").
    package private(set) var unread = ThreadUnreadMark.read
    /// The repliers' avatars.
    private var avatars: [AvatarView] = []
    /// Whether the pointer is over the bar.
    package private(set) var hovered = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// A drawing surface large enough for the hover outline while the button keeps its original bounds.
    private lazy var drawing = Drawing(bar: self)

    /// The widest the hover fill reaches.
    static let hoverLimit: CGFloat = 520
    /// How far the hover outline starts before the bar's leading edge.
    private static let hoverLeadingOutset: CGFloat = 3
    /// How far the hover outline reaches above and below the bar.
    private static let hoverVerticalPadding: CGFloat = 3
    /// The gap between "View thread ›" and the hover outline's trailing end.
    private static let hoverTrailingPadding: CGFloat = 6

    /// The hover frame in leading-to-trailing coordinates. The first avatar is already 3 pt inside the button.
    private var hoverFrame: CGRect {
        CGRect(
            x: -Self.hoverLeadingOutset, y: -Self.hoverVerticalPadding,
            width: min(bounds.width + Self.hoverLeadingOutset, Self.hoverLimit), height: bounds.height + 2 * Self.hoverVerticalPadding)
    }

    /// What each replier's face shows, latest replier first (tests read it).
    package var replierFaces: [AvatarContent] {
        avatars.map(\.content)
    }

    /// An empty bar.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        addSubview(drawing)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        click.acts = { [weak self] in self?.style == .bar }
        click.attach(to: self)
    }

    /// The pointing hand where a click reaches the bar (never on the thread card's divider), and the click on release.
    package let click = RowClickTarget()

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override package var isFlipped: Bool {
        true
    }

    /// How the bar is drawn: the button under a root in the conversation, or the divider under the root in its own
    /// thread card ("4 replies" and a hairline to the card's edge, C54), which is no button.
    package private(set) var style = RepliesBarStyle.bar

    /// Shows the bar of `replies` with the repliers and last reply of `summary`, in `style`, its age told from `today`;
    /// each replier shows their picture among `photos` once decoded, else their default avatar (C28).
    package func show(
        replies: ThreadReplyCount, summary: RepliesSummary?, style: RepliesBarStyle = .bar, today: TranscriptToday = .unknown,
        photos: [PersonPhoto: CGImage] = [:]
    ) {
        self.style = style
        setAccessibilityRole(style == .bar ? .button : .staticText)
        unread = style == .bar ? summary?.unread ?? .read : .read
        // The bar says how many replies are new where the person reads (R18), in the count's own place and weight, so
        // the row keeps its height when the thread is read.
        countText = unread.count > 0 ? L10n.actionsNewReplies(count: unread.count) : RowInteractionsLayout.repliesText(replies)
        lastReplyText = summary.map { RowInteractionsLayout.lastReplyText($0, today: today) } ?? ""
        let repliers = style == .bar ? summary?.repliers ?? [] : []
        if avatars.count != repliers.count {
            avatars.forEach { $0.removeFromSuperview() }
            avatars = repliers.map { _ in AvatarView(side: RowInteractionsLayout.replierSide, surface: .card) }
            avatars.forEach(addSubview)
        }
        for (avatar, replier) in zip(avatars, repliers) {
            avatar.show(TimelinePeoplePhotos.content(of: replier.avatar, user: replier.user.rawValue, in: photos))
        }
        let unreadWords = unread.mentions ? ThreadUnreadWords.of(unread) : ""
        setAccessibilityLabel(([countText] + [unreadWords, lastReplyText].filter { !$0.isEmpty }).joined(separator: ", "))
        needsLayout = true
        drawing.needsDisplay = true
    }

    /// Places the drawing surface behind the avatars, which start at the leading edge of the text column.
    override package func layout() {
        super.layout()
        let mirror = LayoutMirror(self)
        let drawingFrame = style == .bar ? bounds.union(mirror(hoverFrame)) : bounds
        drawing.frame = drawingFrame
        drawing.bounds = drawingFrame
        drawing.needsDisplay = true
        let side = RowInteractionsLayout.replierSide
        var x: CGFloat = 3
        for avatar in avatars {
            avatar.frame = mirror(CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side))
            x += side + FabricMetric[.repliersGap]
        }
    }

    /// Where the unread dot starts, after the avatars.
    private var dotStart: CGFloat {
        guard !avatars.isEmpty else {
            return 3
        }
        let side = RowInteractionsLayout.replierSide
        return 3 + CGFloat(avatars.count) * side + CGFloat(avatars.count - 1) * FabricMetric[.repliersGap] + FabricMetric[.repliesGap]
    }

    /// Where the count starts: after the unread dot when the thread has unread replies.
    private var countStart: CGFloat {
        unread == .read ? dotStart : dotStart + Self.unreadDot + Self.unreadDotGap
    }

    /// The unread dot's side.
    static let unreadDot: CGFloat = 8
    /// The gap between the unread dot and the count.
    static let unreadDotGap: CGFloat = 6

    /// The hover fill, the count, the last reply and, hovered, "View thread ›"; or the thread card's divider. Each is
    /// placed from the leading edge, the right one in a right-to-left language, where the chevron points left.
    private func drawContents() {
        let mirror = LayoutMirror(self)
        if style == .divider {
            let words = NSAttributedString(
                string: countText, attributes: [.font: FabricFont.font(.threadDivider), .foregroundColor: FabricColor.color(.metaText)])
            let size = words.size()
            words.draw(at: CGPoint(x: mirror.x(3, width: size.width), y: (bounds.height - size.height) / 2))
            FabricColor.color(.hairline).setFill()
            mirror(CGRect(x: 3 + size.width + 10, y: floor(bounds.height / 2), width: max(bounds.width - size.width - 13, 0), height: 1)).fill()
            return
        }
        if hovered {
            let strokeWidth = 1 / (FormKit.window(of: self)?.backingScaleFactor ?? 1)
            let fill = mirror(hoverFrame).insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
            let shape = NSBezierPath(roundedRect: fill, xRadius: 6, yRadius: 6)
            FabricColor.color(.cardBackground).setFill()
            shape.fill()
            FabricColor.color(.hairline).setStroke()
            shape.lineWidth = strokeWidth
            shape.stroke()
        }
        if unread != .read {
            FabricColor.color(unread.mentions ? .newLine : .link).setFill()
            let dot = mirror(CGRect(x: dotStart, y: (bounds.height - Self.unreadDot) / 2, width: Self.unreadDot, height: Self.unreadDot))
            NSBezierPath(ovalIn: dot).fill()
        }
        // New replies read in the unread weight, `bodyText` (C53); the count of a read thread in `link`.
        let ink = FabricColor.color(unread.count > 0 ? .bodyText : .link)
        let count = NSAttributedString(string: countText, attributes: [.font: FabricFont.font(.replyCount), .foregroundColor: ink])
        let countSize = count.size()
        let x = countStart
        count.draw(at: CGPoint(x: mirror.x(x, width: countSize.width), y: (bounds.height - countSize.height) / 2))
        let last = NSAttributedString(string: lastReplyText, attributes: [.font: FabricFont.font(.lastReply), .foregroundColor: FabricColor.color(.metaText)])
        let lastSize = last.size()
        last.draw(at: CGPoint(x: mirror.x(x + countSize.width + FabricMetric[.repliesGap], width: lastSize.width), y: (bounds.height - lastSize.height) / 2))
        if hovered {
            let view = NSAttributedString(
                string: L10n.actionsViewThread(), attributes: [.font: FabricFont.font(.viewThread), .foregroundColor: FabricColor.color(.metaText)])
            let viewSize = view.size()
            let end = hoverFrame.maxX - Self.hoverTrailingPadding
            var chevronWidth: CGFloat = 0
            if let image = FabricSymbol.image(SymbolUse(mirror.rightToLeft ? .chevronLeft : .chevronRight, 10)) {
                let tinted = InteractionInk.tinted(image, FabricColor.color(.metaText))
                chevronWidth = tinted.size.width + 4
                tinted.draw(
                    in: mirror(CGRect(x: end - tinted.size.width, y: (bounds.height - tinted.size.height) / 2, width: tinted.size.width, height: tinted.size.height)))
            }
            view.draw(at: CGPoint(x: mirror.x(end - chevronWidth - viewSize.width, width: viewSize.width), y: (bounds.height - viewSize.height) / 2))
        }
    }

    /// Shows or hides the hover state.
    package func setHovered(_ hovered: Bool) {
        guard hovered != self.hovered, style == .bar || !hovered else {
            return
        }
        self.hovered = hovered
        HoverWork.lookChanges += 1
        drawing.needsDisplay = true
        if hovered {
            ListPointerLight.didLight(self)
        } else {
            ListPointerLight.didDim(self)
        }
    }

    /// Joined or left a window: only a part in a window can be under the pointer, and one taken out (its row scrolled
    /// off and set aside for reuse) gets no exit, so its look goes now (`ListPointerLight`).
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
    }

    /// The pointer is at `point`, or off the bar (`ListPointerLight`): the same rule as `pointerIsAt(_:)`, with the
    /// window's hit at `point` when the caller has it.
    package func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        guard let point else {
            setHovered(false)
            return
        }
        setHovered(bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit))
    }

    /// Tracks the pointer for the hover fill.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        click.install(on: self)
    }

    /// The pointer is at `point` (window coordinates), from its own tracking or from the timeline after a scroll moved the
    /// bar under a still pointer: the bar shows its hover where the pointer is over it and a click there would reach it
    /// (the window's hit test runs only when the point is inside the bar), so not under the next message's hover bar, which rises over this bar's lower part, nor under
    /// anything else lying over it.
    package func pointerIsAt(_ point: CGPoint) {
        setHovered(bounds.contains(convert(point, from: nil)) && receivesClick(at: point))
    }

    /// The pointer entered.
    override package func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over the bar, onto or off a part something else covers.
    override package func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer left.
    override package func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    /// A press on the bar: it takes the click rather than the row under it.
    override package func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
    }

    /// A release over the bar after a press on it opens the thread; one dragged off does nothing.
    override package func mouseUp(with event: NSEvent) {
        click.release(event, in: self, perform: onActivate)
    }

    /// VoiceOver and Full Keyboard Access open the thread, once the press has been answered: the card opening changes
    /// the window while the press waits for its answer (`TimelineMessageElement.afterAnswering`).
    override package func accessibilityPerformPress() -> Bool {
        guard style == .bar else {
            return false
        }
        let activate = onActivate
        TimelineMessageElement.afterAnswering { activate() }
        return true
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawing.needsDisplay = true
    }

    /// Paints in the button's coordinates, including the padding beyond its hit area.
    private final class Drawing: NSView {
        /// The bar whose contents this view paints.
        private weak var bar: RepliesBarView?

        /// A drawing surface for `bar`, which VoiceOver does not read: the bar is the element.
        init(bar: RepliesBarView) {
            self.bar = bar
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        /// Never made from an archive.
        required init?(coder: NSCoder) {
            nil
        }

        /// Flipped, as the bar is, so both share one coordinate space.
        override var isFlipped: Bool { true }

        /// Paints the bar's contents, the hover outline included.
        override func draw(_ dirtyRect: NSRect) {
            bar?.drawContents()
        }

        /// Takes no clicks: the bar, with its own bounds, is what a click reaches.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

/// How the replies bar draws.
nonisolated package enum RepliesBarStyle: Sendable, Hashable {
    /// The button under a root in the conversation.
    case bar
    /// The divider under the root in its own thread card.
    case divider
}


/// The words of a thread's unread mark, for VoiceOver and the thread list: none for a read thread.
package enum ThreadUnreadWords {
    /// "Unread replies", "Unread replies that mention you", or nothing.
    package static func of(_ mark: ThreadUnreadMark) -> String {
        switch mark {
        case .read: ""
        case .unread: L10n.threadNewReplies()
        case .mentioned: L10n.threadMentionsYou()
        }
    }
}
