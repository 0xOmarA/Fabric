package import AppKit
internal import FabricComponents
internal import FabricPlatform
package import FabricPresentation
internal import FabricCore
internal import FabricStrings
package import FabricSync

/// A rich reply's context in its name row (DESIGN.md C52, Slack's "replied to"): `arrowshape.turn.up.left` at 11 pt and
/// "replied to Ava Chen" in 12.5 pt `metaText`, the name in Semibold body ink. It is part of the reply's button that
/// scrolls to the original.
package final class ReplyContextView: NSView, SuiteNontrackingPress {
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

    override package var mouseDownCanMoveWindow: Bool { false }

    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        words?.opensOriginal == true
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

    /// The width the name row reserves for the kit's text and reply icon.
    package var fittingWidth: CGFloat {
        words.map { Self.ink($0).fittingWidth } ?? 0
    }

    /// Supplies the common painter with the current app palette and the localized words.
    private static func ink(_ words: ReplyQuoteText) -> MessageReplyInk.Context {
        .init(
            text: words.context, name: words.name?.revealForDisplay(), font: FabricFont.font(.replyContext),
            emphasis: FabricFont.font(size: MessageReplyInk.emphasizedPointSize, weight: .semibold, design: .standard),
            main: FabricColor.color(.bodyText), secondary: FabricColor.color(.metaText))
    }

    /// Paints the part without changing the row's click policy or measured name lane.
    override package func draw(_ dirtyRect: NSRect) {
        guard let words else { return }
        let arrow = FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, MessageReplyInk.symbolPointSize)).map { InteractionInk.tinted($0, FabricColor.color(.metaText)) }
        Self.ink(words).draw(in: bounds, direction: userInterfaceLayoutDirection, arrow: arrow)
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
package final class ReplyQuoteView: NSView, SuiteNontrackingPress {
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

    override package var mouseDownCanMoveWindow: Bool { false }

    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        words?.opensOriginal == true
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

    /// Passes the quote's resolved state and palette to the C52 painter.
    override package func draw(_ dirtyRect: NSRect) {
        guard let words else { return }
        let colour = FabricColor.color(.metaText)
        let icon = words.symbol.flatMap { FabricSymbol.image(SymbolUse($0, MessageReplyInk.symbolPointSize)) }.map { InteractionInk.tinted($0, colour) }
        MessageReplyInk.Quote(
            line: words.line, font: FabricFont.font(.replyQuote), state: words.style == .state,
            ink: colour, rule: FabricColor.color(.quoteBar), image: icon
        ).draw(in: bounds, direction: userInterfaceLayoutDirection)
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

/// The replies bar under a thread root (DESIGN.md C53, Slack's thread summary, `c-message__reply_bar`): a 34 pt box that
/// starts 5 pt before the text column, its up to three 24 pt repliers 4 pt apart 5 pt inside it, at the text column, and
/// 7 pt on the count in 13 pt Bold `link`, all one button that opens the thread card. Hovered, as Slack's bar, it shows
/// the last reply ("Today at 9:46 AM", "Last reply 3 days ago") in 13 pt `repliesBarDetail` 8 pt after the count and a
/// `repliesBarChevron` › centred 14 pt from its trailing edge, the box filled with a 1 pt `repliesBarEdge`; at rest the
/// count stands alone. VoiceOver reads the last reply either way.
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
    /// The surface the bar draws on: the bar's box, and the divider's count where it overhangs the bounds.
    private let drawing = ReplySummaryView(
        ink: { host in (host as? RepliesBarView).map { $0.drawingInk(rightToLeft: LayoutMirror($0).rightToLeft) } })

    /// The widest the hover fill reaches.
    static let hoverLimit = ReplySummaryLayout.hoverLimit

    /// What each replier's face shows, latest replier first (tests read it).
    package var replierFaces: [AvatarContent] {
        avatars.map(\.content)
    }

    /// An empty bar.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        drawing.appearanceHost = self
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
    /// Whether the thread is open beside the conversation. An opened thread has been seen: the bar says "N replies" with
    /// no dot from the frame the panel shows its replies, whatever the stored mark says until the read reaches the store
    /// (the owner's report of 2026-11-24).
    package var openBeside = false {
        didSet {
            if openBeside != oldValue {
                showAgain()
            }
        }
    }
    /// What `show` was last given, so the bar can be drawn again when `openBeside` changes.
    private var shown: (replies: ThreadReplyCount, summary: RepliesSummary?, today: TranscriptToday, photos: [PersonPhoto: CGImage])?

    /// Draws the bar again from what `show` was last given.
    private func showAgain() {
        guard let shown else {
            return
        }
        show(replies: shown.replies, summary: shown.summary, style: style, today: shown.today, photos: shown.photos)
    }

    /// Shows the bar of `replies` with the repliers and last reply of `summary`, in `style`, its age told from `today`;
    /// each replier shows their picture among `photos` once decoded, else their default avatar (C28).
    package func show(
        replies: ThreadReplyCount, summary: RepliesSummary?, style: RepliesBarStyle = .bar, today: TranscriptToday = .unknown,
        photos: [PersonPhoto: CGImage] = [:]
    ) {
        self.style = style
        shown = (replies, summary, today, photos)
        setAccessibilityRole(style == .bar ? .button : .staticText)
        unread = style == .bar && !openBeside ? summary?.unread ?? .read : .read
        // The bar says how many replies are new where the person reads (R18), in the count's own place and weight, so
        // the row keeps its height when the thread is read.
        countText = unread.count > 0 ? L10n.actionsNewReplies(count: unread.count) : RowInteractionsLayout.repliesText(replies)
        lastReplyText = summary.map { RowInteractionsLayout.lastReplyText($0, replies: replies, today: today) } ?? ""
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

    /// Places the faces and the drawing surface from the same summary layout.
    override package func layout() {
        super.layout()
        let mirror = LayoutMirror(self)
        let ink = drawingInk(rightToLeft: mirror.rightToLeft)
        let metrics = ReplySummaryMetrics(
            faceSide: RowInteractionsLayout.replierSide, faceGap: FabricMetric[.repliersGap], labelGap: FabricMetric[.repliesGap],
            countGap: FabricMetric[.repliesCountGap])
        let geometry = ReplySummaryLayout(
            bounds: bounds, variant: style == .bar ? .bar : .divider, faceCount: avatars.count,
            countSize: ink.count.size(), lastSize: ink.last.size(), cueSize: ink.cue.size(), chevronSize: ink.chevron?.size ?? .zero,
            unread: unread != .read, rightToLeft: mirror.rightToLeft, metrics: metrics)
        // The divider's count overhangs the bounds.
        let drawingFrame = bounds.union(geometry.count)
        drawing.frame = drawingFrame
        drawing.bounds = drawingFrame
        for (avatar, frame) in zip(avatars, geometry.faces) {
            avatar.frame = frame
        }
        drawing.show(geometry)
    }

    /// The font and colours of the counts, marks and cue in the current appearance.
    private func drawingInk(rightToLeft: Bool) -> ReplySummaryInk {
        let countFont = FabricFont.font(style == .divider ? .threadDivider : .replyCount)
        let countRole: ColourRole = style == .divider ? .threadDividerCount : (unread.count > 0 ? .bodyText : .link)
        let chevron = FabricSymbol.image(SymbolUse(rightToLeft ? .chevronLeft : .chevronRight, ReplySummaryLayout.cueChevronSide))
        // Slack's bar names no action on hover: the › alone says the bar opens the thread.
        return ReplySummaryInk(
            labels: (countText, lastReplyText, ""),
            type: (countFont, FabricFont.font(.lastReply), FabricFont.font(.viewThread)),
            countColour: FabricColor.color(countRole), secondary: FabricColor.color(.repliesBarDetail),
            chevron: chevron.map { InteractionInk.tinted($0, FabricColor.color(.repliesBarChevron)) },
            edge: FabricColor.color(style == .divider ? .threadDividerRule : .repliesBarEdge), background: FabricColor.color(.cardBackground),
            dot: FabricColor.color(unread.mentions ? .newLine : .link), rightToLeft: rightToLeft, lastAtRest: false)
    }

    /// Shows or hides the hover state.
    package func setHovered(_ hovered: Bool) {
        guard hovered != self.hovered, style == .bar || !hovered else {
            return
        }
        self.hovered = hovered
        HoverWork.lookChanges += 1
        drawing.hovered = hovered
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
    override package var mouseDownCanMoveWindow: Bool { false }

    /// Opening a thread is safe on the click that brings the window forward. The thread's
    /// own reply count is a divider, with no action.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        style == .bar
    }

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
