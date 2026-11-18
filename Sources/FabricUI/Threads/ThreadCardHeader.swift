package import AppKit
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54) as Slack's thread pane heads it (threads/002, /006, /009): a 51 pt title
/// row with a hard edge and no rule under it, "Thread" in 18 pt Black at the header's leading inset, centred where the
/// conversation's title is, then the thread's room in 13 pt `headerSecondary` on the title's baseline, its ink 11 pt
/// after the title's: "# name" for a channel, Slack's padlock and the name for a private room, the name alone for a
/// one-to-one conversation, truncated before the buttons. Trailing, ⋮ and close as plain glyphs, close centred 25 pt from the trailing edge and ⋮ 36 pt before it.
///
/// The room's name is a link (C54): underlined while hovered, the pointing hand over it, and a click shows the thread's
/// root in the conversation card. ⋮, close and the room's name act on the first click from another app, as the
/// conversation header's buttons do.
package final class ThreadCardHeader: NSView {
    /// The header's height: the title row, and the point under it the conversation's header gives its hairline.
    package static let height = ConversationHeaderView.titleOnlyHeight
    /// The title row's height.
    package static let titleRow = ConversationHeaderView.titleRow
    /// A button's side.
    package static let buttonSide = ConversationHeaderView.buttonSide
    /// The space between ⋮ and close.
    package static let buttonGap: CGFloat = 8
    /// The title's ink to the room's (threads/009).
    package static let titleToRoom: CGFloat = 11
    /// The private room's padlock: Slack's, at the room name's size.
    package static let padlockSize = CGSize(width: 9.5, height: 11)
    /// The padlock's ink to the name's.
    package static let padlockToName: CGFloat = 4

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋮ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    /// Where a click on the room's name goes: the conversation card shows the thread's root.
    package var onShowRoot: () -> Void = {}
    /// "Thread".
    package let title = NSTextField(labelWithString: L10n.threadCardTitle())
    /// The thread's room: "# name" for a channel, the name after the padlock for a private room; a link to the root.
    package let room = ContentLinkButton(title: "", font: FabricFont.font(.headerSubtitle), ink: .fixed(.headerSecondary))
    /// A private room's padlock.
    package let padlock = NSImageView()
    /// ⋮.
    package let more = HeaderFirstClickButton()
    /// Close.
    package let close = HeaderFirstClickButton()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: Self.height))
        wantsLayer = true
        title.font = FabricFont.font(.headerTitle)
        title.setVoiceOverHeading()
        room.cell?.lineBreakMode = .byTruncatingTail
        room.target = self
        room.action = #selector(roomPressed(_:))
        padlock.image = SlackGlyph.padlock.image(label: "")
        padlock.imageScaling = .scaleProportionallyUpOrDown
        padlock.hideFromVoiceOver()
        padlock.isHidden = true
        for (button, label) in [(more, L10n.threadCardMore()), (close, L10n.threadCardClose())] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = label
            button.setVoiceOverLabel(label)
            button.target = self
        }
        more.image = ConversationHeaderView.verticalEllipsis()
        close.image = FabricSymbol.image(SymbolUse(.xmark, 16))
        more.action = #selector(morePressed(_:))
        close.action = #selector(closePressed(_:))
        for view in [title, padlock, room, more, close] as [NSView] {
            addSubview(view)
        }
        refreshColours()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Laid out from the top.
    override package var isFlipped: Bool {
        true
    }

    /// Shows the room of `content` after the title, and gives it to VoiceOver as the header's value: a channel's name
    /// after "# ", a private room's after the padlock, a one-to-one conversation's alone (Slack never puts a padlock on
    /// a DM); nothing, glyph included, while the room's name is not known.
    package func show(_ content: ThreadCardContent) {
        let named = !content.roomName.isEmpty
        switch content.kind {
        case .channel:
            room.title = named ? "# " + content.roomName : ""
            padlock.isHidden = true
        case .privateRoom:
            room.title = content.roomName
            padlock.isHidden = !named
        case .directMessage, .unknown:
            room.title = content.roomName
            padlock.isHidden = true
        }
        room.toolTip = content.roomName
        setAccessibilityValue(content.roomName)
        needsLayout = true
    }

    /// The title row: the title, the room after it on its baseline, and the buttons.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let side = Self.buttonSide
        let top = ((Self.titleRow - side) / 2).rounded()
        close.frame = CGRect(x: width - FabricMetric[.headerTrailing] - side, y: top, width: side, height: side)
        more.frame = CGRect(x: close.frame.minX - Self.buttonGap - side, y: top, width: side, height: side)
        let end = more.frame.minX - 8
        let titleSize = title.fittingSize
        title.frame = CGRect(
            x: FabricMetric[.headerLeading], y: ((Self.titleRow - titleSize.height) / 2).rounded(),
            width: min(titleSize.width, max(end - FabricMetric[.headerLeading], 0)), height: titleSize.height)
        let titleInk = HeaderTabCell.ink(of: title.attributedStringValue)
        var x = title.frame.minX + 2 + titleInk.start + titleInk.width + Self.titleToRoom
        let baseline = title.frame.minY + title.firstBaselineOffsetFromTop
        if !padlock.isHidden {
            padlock.frame = CGRect(x: x, y: baseline - Self.padlockSize.height, width: Self.padlockSize.width, height: Self.padlockSize.height)
            x = padlock.frame.maxX + Self.padlockToName
        }
        let roomSize = room.intrinsicContentSize
        let roomInk = room.title.isEmpty ? 0 : max(HeaderTabCell.ink(of: room.attributedTitle).start, 0)
        let leading = x - roomInk
        room.isHidden = room.title.isEmpty || end - leading < 24
        room.frame = CGRect(x: leading, y: 0, width: max(min(roomSize.width, end - leading), 0), height: roomSize.height)
        room.frame.origin.y = (baseline - room.firstBaselineOffsetFromTop).rounded()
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
            padlock.contentTintColor = FabricColor.color(.headerSecondary)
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

/// A header button of the thread card (⋮, close): a key stop with the pointing hand that acts on the first click from
/// another app, as the conversation header's buttons do (the lead's list, 2026-11-13).
package final class HeaderFirstClickButton: KeyStopButton {
    /// A header button acts on the first click even while Fabric's window is not the active one.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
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
