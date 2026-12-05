package import AppKit
package import FabricComponents
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54) as Slack's thread pane heads it: a 51 pt title row with a hard edge and no
/// rule under it, "Thread" alone in 15 pt Black 16 pt in, as Slack pads its thread pane's header, centred where the
/// conversation's title is, and trailing, ⋮ and close as icon buttons, close centred 26 pt from the trailing edge and ⋮ 32 pt before it,
/// whose plate while hovered is Slack's brighter one for this header.
/// Slack names no conversation there while the thread's own shows beside it, and the card only ever shows a thread of
/// the conversation beside it, so the room is VoiceOver's value alone; the root's time is the link back to the root in
/// the conversation, as Slack's "Open in channel" time is.
///
/// ⋮ and close act on the first click from another app, as the conversation header's buttons do.
package final class ThreadCardHeader: ThreadPanelHeader {
    /// The header's height: the title row, and the point under it the conversation's header gives its hairline.
    package static let height = ConversationHeaderView.titleOnlyHeight
    /// The title row's height.
    package static let titleRow = ConversationHeaderView.titleRow
    /// A button's side.
    package static let buttonSide = IconButtonShape.header.side

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋮ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    /// "Thread".
    package let title: NSTextField
    /// The thread actions menu.
    package let more: IconButton
    /// Close the thread panel.
    package let close: IconButton

    /// An empty header.
    package init() {
        let title = detailsLabel(L10n.threadCardTitle(), font: FabricFont.font(.threadTitle))
        let more = IconButton(image: ConversationHeaderView.verticalEllipsis(), tint: .headerIconGlyph, label: L10n.threadCardMore())
        let close = IconButton(
            image: FabricSymbol.image(SymbolUse(.xmark, ThreadHeaderTokens.threadCloseGlyph)), tint: .headerIconGlyph, label: L10n.threadCardClose())
        self.title = title
        self.more = more
        self.close = close
        let metrics = ThreadPanelHeaderMetrics(
            titleRow: Self.titleRow, leading: ThreadHeaderTokens.leading, trailing: ThreadHeaderTokens.trailing, buttonSide: Self.buttonSide,
            buttonGap: ThreadHeaderTokens.buttonGap)
        super.init(metrics: metrics, heading: title, more: more, close: close)
        title.setVoiceOverHeading()
        for button in [more, close] {
            button.reach = .local
            button.hoverFill = .threadHeaderIconHover
            button.target = self
        }
        more.action = #selector(morePressed(_:))
        close.action = #selector(closePressed(_:))
        refreshColours()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Gives VoiceOver the thread's room as the header's value.
    package func show(_ content: ThreadCardContent) {
        more.isHidden = false
        setAccessibilityValue(content.roomName.isEmpty ? nil : content.roomName)
        needsLayout = true
    }

    /// Keeps Close visible while there is no root to act on.
    package func showAwaitingRoot() {
        more.isHidden = true
        setAccessibilityValue(nil)
        needsLayout = true
    }

    /// Places the title and the buttons.
    override package func layout() {
        super.layout()
        layoutHeader()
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
