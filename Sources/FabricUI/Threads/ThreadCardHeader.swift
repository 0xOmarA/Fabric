package import AppKit
package import FabricComponents
internal import FabricStrings
package import FabricPresentation

/// The thread card's title, actions and, when the question has scrolled away,
/// a single line identifying it within the same fixed-height header.
/// Slack names no conversation there while the thread's own shows beside it, and the card only ever shows a thread of
/// the conversation beside it, so the room is VoiceOver's value alone; the root's time is the link back to the root in
/// the conversation, as Slack's "Open in channel" time is.
///
/// Filling the conversation's place in a narrow window (`stacked`), it heads the pane as Slack's full-pane thread does:
/// a back chevron, "Thread", then the room, and ⋮ where close was.
///
/// ⋮ and close act on the first click from another app, as the conversation header's buttons do.
package final class ThreadCardHeader: ThreadPanelHeader {
    /// The header's height: the title row alone, as Slack's pane header has no rule under it.
    package static let height = ThreadHeaderTokens.height
    package static let titleRow = ThreadHeaderTokens.height
    package static let buttonSide = IconButtonShape.header.side

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋮ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    var onLatest: () -> Void = {}
    let latest = FormButton(title: "", style: .plain, font: FormKit.helpFont, ink: .link)
    private var offeredCount: Int?
    /// "Thread".
    package let title: NSTextField
    /// The thread actions menu.
    package let more: IconButton
    /// Close the thread panel.
    package let close: IconButton
    /// Back to the conversation, while the card fills its place.
    package let back: IconButton
    /// The room after "Thread", while the card fills the conversation's place.
    package let room: NSTextField
    /// The opening message, only while it is above the visible replies.
    package let subject = detailsLabel("", font: FabricFont.font(.headerTopic))
    private let divider = ConversationHeaderChrome()
    private let privacy = PrivacyBadgeStyle.make()
    private var notEncrypted = false
    /// The back button's leading inset, the conversation header's.
    static let backLeading: CGFloat = 18
    /// The gap between the back button and "Thread".
    static let stackedGap: CGFloat = 6
    /// The gap between "Thread" and the room.
    static let roomGap: CGFloat = 5

    /// Whether the card fills the conversation's place, so the header names the room and leads with back.
    package var stacked = false {
        didSet {
            guard stacked != oldValue else { return }
            updateCloseControl()
        }
    }

    package var closesToActivity = false {
        didSet {
            if closesToActivity != oldValue { updateCloseControl() }
        }
    }

    private func updateCloseControl() {
        back.isHidden = !stacked || closesToActivity
        close.isHidden = !back.isHidden
        room.isHidden = !stacked
        needsLayout = true
    }

    /// An empty header.
    package init() {
        let title = detailsLabel(L10n.threadCardTitle(), font: FabricFont.font(.headerTitle))
        let more = IconButton(image: ConversationHeaderView.verticalEllipsis(), tint: .headerIconGlyph, label: L10n.threadCardMore())
        let close = IconButton(
            image: FabricSymbol.image(SymbolUse(.xmark, ThreadHeaderTokens.threadCloseGlyph)), tint: .headerIconGlyph, label: L10n.threadCardClose())
        let back = IconButton(
            image: FabricSymbol.image(SymbolUse(.chevronLeft, ThreadHeaderTokens.backGlyph)), tint: .headerIconGlyph, label: L10n.threadCardBack())
        let room = detailsLabel("", font: FabricFont.font(.headerTopic))
        self.title = title
        self.more = more
        self.close = close
        self.back = back
        self.room = room
        let metrics = ThreadPanelHeaderMetrics(
            titleRow: Self.titleRow, leading: ThreadHeaderTokens.leading, trailing: ThreadHeaderTokens.trailing, buttonSide: Self.buttonSide,
            buttonGap: ThreadHeaderTokens.buttonGap)
        super.init(metrics: metrics, heading: title, more: more, close: close)
        title.setVoiceOverHeading()
        room.lineBreakMode = .byTruncatingTail
        room.hideFromVoiceOver()
        for view in [back, room, privacy, subject, latest, divider] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
        for button in [more, close, back] {
            button.reach = .local
            button.hoverFill = .threadHeaderIconHover
            button.target = self
        }
        more.action = #selector(morePressed(_:))
        latest.target = self
        latest.action = #selector(latestPressed)
        close.action = #selector(closePressed(_:))
        back.action = #selector(closePressed(_:))
        refreshColours()
    }

    /// Gives VoiceOver the thread's room as the header's value.
    package func show(_ content: ThreadCardContent) {
        more.isHidden = false
        notEncrypted = content.notEncrypted
        setAccessibilityValue(content.roomName.isEmpty ? nil : content.roomName)
        room.stringValue = content.kind == .channel ? "# " + content.roomName : content.roomName
        needsLayout = true
    }

    func showSubject(_ text: String) {
        guard subject.stringValue != text else { return }
        subject.stringValue = text
        needsLayout = true
    }

    /// A floating count can cover a whole line in the compact thread pane.
    func offerLatest(onEarlierPage earlier: Bool, newReplies count: Int) {
        let next = earlier || count > 0 ? count : nil
        guard next != offeredCount else { return }
        offeredCount = next
        latest.isHidden = next == nil
        if let next {
            let label = next > 0 ? L10n.actionsNewReplies(count: next) : L10n.menuJumpToLatest()
            ConversationHeaderView.configureCompactJump(latest, kind: .newBelow, count: next, label: label)
        }
        needsLayout = true
    }

    @objc private func latestPressed() {
        if offeredCount != nil { onLatest() }
    }

    /// Keeps Close visible while there is no root to act on.
    package func showAwaitingRoot() {
        more.isHidden = true
        notEncrypted = false
        room.stringValue = ""
        setAccessibilityValue(nil)
        needsLayout = true
    }

    /// Places the title and the buttons.
    override package func layout() {
        super.layout()
        layoutHeader()
        privacy.isHidden = !notEncrypted || !(stacked || closesToActivity)
        if stacked && !closesToActivity {
            more.frame = close.frame
            let side = Self.buttonSide
            back.frame = CGRect(x: Self.backLeading, y: ((Self.titleRow - side) / 2).rounded(), width: side, height: side)
            title.frame.origin.x = back.frame.maxX + Self.stackedGap
        }
        var end = more.frame.minX - ThreadPanelHeaderMetrics.titleClearance
        subject.isHidden = subject.stringValue.isEmpty || title.isHidden
        divider.isHidden = subject.isHidden
        divider.frame = CGRect(x: 0, y: Self.titleRow - 1, width: bounds.width, height: 1)
        // Keep the title and actions stationary as the root scrolls past. In a full-pane
        // thread the room name and encryption status already occupy the rest of this row.
        let secondLine = !subject.isHidden && (stacked || !privacy.isHidden)
        if secondLine {
            let line = subject.fittingSize.height
            title.frame.origin.y = ((Self.titleRow - title.frame.height - line) / 2).rounded(.down)
            subject.frame = CGRect(x: title.frame.minX, y: title.frame.maxY, width: max(0, end - title.frame.minX), height: line)
        }
        if !latest.isHidden {
            let width = max(Self.buttonSide, latest.intrinsicContentSize.width + 4)
            let y = max(0, (title.frame.midY - Self.buttonSide / 2).rounded())
            let height = secondLine ? min(Self.buttonSide, subject.frame.minY - y) : Self.buttonSide
            latest.frame = CGRect(x: end - width, y: y, width: width, height: height)
            end = latest.frame.minX - Self.roomGap
        }
        if !subject.isHidden && !secondLine {
            let x = title.frame.maxX + ConversationHeaderChrome.titleGap
            let baseline = title.frame.minY + title.firstBaselineOffsetFromTop
            subject.frame = CGRect(
                x: x, y: (baseline - subject.firstBaselineOffsetFromTop).rounded(.down),
                width: max(0, end - x), height: subject.fittingSize.height)
        }
        guard stacked || !privacy.isHidden else { return }
        let size = room.isHidden ? CGSize.zero : room.fittingSize
        let start = title.frame.maxX + Self.roomGap
        let space = end - start - Self.roomGap - size.width
        let badgeWidth = privacy.isHidden ? 0 : privacy.width(fitting: space)
        let roomEnd = privacy.isHidden ? end : end - badgeWidth - Self.roomGap
        room.frame = CGRect(
            x: start, y: (title.frame.minY + title.firstBaselineOffsetFromTop - room.firstBaselineOffsetFromTop).rounded(.down),
            width: max(0, min(size.width, roomEnd - start)), height: size.height)
        if !privacy.isHidden {
            privacy.frame = CGRect(x: room.isHidden ? start : room.frame.maxX + Self.roomGap, y: title.frame.midY - 10, width: badgeWidth, height: 20)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The title's colour in the header's appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            title.textColor = FabricColor.color(.bodyText)
            room.textColor = FabricColor.color(.threadStackedRoom)
            subject.textColor = room.textColor
            divider.show(FabricColor.color(.hairline))
        }
    }

    /// ⋮ was pressed.
    @objc private func morePressed(_ sender: NSButton) {
        onMore(sender)
    }

    /// Close was pressed.
    @objc private func closePressed(_ sender: NSButton) {
        onClose()
    }
}

/// The thread card's rows (DESIGN.md C54): the root first, then the thread's own rows. The thread's order never holds
/// the root; the thread window reads it beside its rows in the same snapshot, so its reactions, reply count, edits and
/// removal show as they happen. Before that first read the root the card was opened from shows, so the card never opens
/// on replies without the message they answer.
///
/// Under the root's "N replies" divider the card shows the replies and nothing before them, as Slack's thread pane does
/// (`threads/001`): no gap row for the thread's start not read yet, whose replies load as the card's top is reached, and
/// no day separator before the first reply. Loading shows no spinner (DESIGN.md 3.9, "Loading a thread"), and an offline
/// card shows its cached replies right under the root.
nonisolated package enum ThreadCardRows {
    /// The root the card shows: the thread window's once it has read, else the one the card was opened from.
    package static func root(_ read: ThreadRootRead, opening: TimelineItem?) -> TimelineItem? {
        switch read {
        case .read(let root): root
        case .notRead: opening
        }
    }

    /// `root` first, then the thread's `rows` from its first reply on: the gaps and the day separator before it go.
    package static func rows(_ rows: [TimelineItem], root: TimelineItem?) -> [TimelineItem] {
        let replies = rows.filter { $0.id != root?.id }
        let first = replies.firstIndex { !leadsTheReplies($0) } ?? replies.endIndex
        return (root.map { [$0] } ?? []) + replies[first...]
    }

    /// Whether `item` is a row the card leaves out before the first reply: a gap or a day separator.
    private static func leadsTheReplies(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .gap, .daySeparator, .windowEdge: true
        default: false
        }
    }
}
