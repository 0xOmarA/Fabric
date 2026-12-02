package import AppKit
package import FabricComponents
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54) as Slack's thread pane heads it (threads/002, /006, /009): a 51 pt title
/// row with a hard edge and no rule under it, "Thread" in 18 pt Black at the header's leading inset, centred where the
/// conversation's title is, then the thread's room in 13 pt `headerSecondary` on the title's baseline, its ink 11 pt
/// after the title's: "# name" for a channel, the membership mark and the name for a private room, the name alone for a
/// one-to-one conversation, truncated before the buttons. Trailing, ⋮ and close as plain glyphs, close centred 25 pt from the trailing edge and ⋮ 36 pt before it.
///
/// The room's name is a link (C54): underlined while hovered, the pointing hand over it, and a click shows the thread's
/// root in the conversation card. ⋮, close and the room's name act on the first click from another app, as the
/// conversation header's buttons do.
package final class ThreadCardHeader: ThreadPanelHeader {
    /// The header's height: the title row, and the point under it the conversation's header gives its hairline.
    package static let height = ConversationHeaderView.titleOnlyHeight
    /// The title row's height.
    package static let titleRow = ConversationHeaderView.titleRow
    /// A button's side.
    package static let buttonSide = ConversationHeaderView.buttonSide
    /// Whether the loaded room has a visible private-room identity.
    private var isPrivateRoom = false

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋮ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    /// Where a click on the room's name goes: the conversation card shows the thread's root.
    package var onShowRoot: () -> Void = {}
    /// "Thread".
    package let title: NSTextField
    /// The thread's room, linked to the root message.
    package let room: ContentLinkButton
    /// A private room's membership mark.
    package let roomMark: NSImageView
    /// The thread actions menu.
    package let more: KeyStopButton
    /// Close the thread panel.
    package let close: KeyStopButton

    /// An empty header.
    package init() {
        let title = detailsLabel(L10n.threadCardTitle(), font: FabricFont.font(.headerTitle))
        let room = ContentLinkButton(title: "", font: FabricFont.font(.headerSubtitle), ink: .fixed(.headerSecondary))
        let mark = DetailsGlyphs.decorativeView(FabricSymbol.image(SymbolUse(.person2, ThreadPanelHeaderMetrics.markSize.width)))
        let more = KeyStopButton()
        let close = KeyStopButton()
        self.title = title
        self.room = room
        roomMark = mark
        self.more = more
        self.close = close
        let metrics = ThreadPanelHeaderMetrics(
            titleRow: Self.titleRow, leading: FabricMetric[.headerLeading], trailing: FabricMetric[.headerTrailing], buttonSide: Self.buttonSide)
        super.init(metrics: metrics, heading: title, room: room, mark: mark, more: more, close: close)
        title.setVoiceOverHeading()
        room.cell?.lineBreakMode = .byTruncatingTail
        room.target = self
        room.action = #selector(roomPressed(_:))
        roomMark.imageScaling = .scaleProportionallyUpOrDown
        roomMark.hideFromVoiceOver()
        roomMark.isHidden = true
        for (button, label) in [(more, L10n.threadCardMore()), (close, L10n.threadCardClose())] {
            button.reach = .local
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = label
            button.setVoiceOverLabel(label)
            button.target = self
        }
        more.image = ConversationHeaderView.verticalEllipsis()
        close.image = FabricSymbol.image(SymbolUse(.xmark, ThreadHeaderTokens.closeGlyph))
        more.action = #selector(morePressed(_:))
        close.action = #selector(closePressed(_:))
        refreshColours()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the room of `content` after the title, and gives it to VoiceOver as the header's value: a channel's name
    /// after "# ", a private room's after its mark, a one-to-one conversation's alone (Slack never puts a padlock on
    /// a DM); nothing, glyph included, while the room's name is not known.
    package func show(_ content: ThreadCardContent) {
        more.isHidden = false
        let named = !content.roomName.isEmpty
        isPrivateRoom = content.kind == .privateRoom && named
        room.title = content.kind == .channel && named ? "# " + content.roomName : content.roomName
        let kind = isPrivateRoom ? L10n.headerPrivateRoom() : nil
        let encryption = content.notEncrypted ? "Messages not encrypted" : nil
        room.toolTip = [content.roomName, kind, encryption].compactMap { $0 }.joined(separator: " · ")
        room.setVoiceOverHelp([kind, encryption].compactMap { $0 }.joined(separator: ". "))
        setAccessibilityValue(content.roomName)
        needsLayout = true
    }

    /// Keeps Close visible while there is no root to jump to or act on.
    package func showAwaitingRoot() {
        isPrivateRoom = false
        room.title = ""
        room.toolTip = nil
        room.isHidden = true
        roomMark.isHidden = true
        more.isHidden = true
        setAccessibilityValue(nil)
        needsLayout = true
    }

    /// Supplies the native typography's ink edges to the kit's measured title row.
    override package func layout() {
        super.layout()
        let titleInk = HeaderTabCell.ink(of: title.attributedStringValue)
        let roomInk = room.title.isEmpty ? 0 : max(HeaderTabCell.ink(of: room.attributedTitle).start, 0)
        layoutHeader(titleInkEnd: titleInk.start + titleInk.width, roomInkStart: roomInk, showsMark: isPrivateRoom)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// Every colour in the header's appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            title.textColor = FabricColor.color(.nameText)
            roomMark.contentTintColor = FabricColor.color(.headerSecondary)
            more.contentTintColor = FabricColor.color(.headerGlyph)
            close.contentTintColor = FabricColor.color(.headerGlyph)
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

    /// The room's name was clicked: the conversation shows the root.
    @objc private func roomPressed(_ sender: NSButton) {
        onShowRoot()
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
