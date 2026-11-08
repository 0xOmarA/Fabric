package import AppKit
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54) as Slack's thread pane heads it: the title row and its 1 pt `hairline`,
/// 51 pt with a hard edge, "Thread" in 18 pt Black at the header's leading inset, centred where the conversation's title
/// is; trailing, ⋮ and close as plain glyphs, close centred 25 pt from the trailing edge and ⋮ 36 pt before it. Slack
/// names the room only in the composer's "Also send to" line, so the header does not draw it; VoiceOver reads it as
/// the header's value.
package final class ThreadCardHeader: NSView {
    /// The header's height: the title row and the hairline.
    package static let height = ConversationHeaderView.titleOnlyHeight
    /// The title row's height.
    package static let titleRow = ConversationHeaderView.titleRow
    /// A button's side.
    package static let buttonSide = ConversationHeaderView.buttonSide
    /// The space between ⋮ and close.
    package static let buttonGap: CGFloat = 8

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋮ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    /// "Thread".
    private let title = NSTextField(labelWithString: L10n.threadCardTitle())
    /// ⋮.
    private let more = NSButton()
    /// Close.
    private let close = NSButton()
    /// The hairline.
    private let hairline = NSView()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: Self.height))
        wantsLayer = true
        title.font = FabricFont.font(.headerTitle)
        title.setAccessibilityRole(.staticText)
        for (button, label) in [(more, L10n.threadCardMore()), (close, L10n.threadCardClose())] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
        }
        more.image = ConversationHeaderView.verticalEllipsis()
        close.image = FabricSymbol.image(SymbolUse(.xmark, 16))
        more.action = #selector(morePressed(_:))
        close.action = #selector(closePressed(_:))
        hairline.wantsLayer = true
        for view in [title, more, close, hairline] as [NSView] {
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

    /// Shows the room of `content`, for VoiceOver: the header draws only "Thread", as Slack's.
    package func show(_ content: ThreadCardContent) {
        setAccessibilityValue(content.roomName)
        needsLayout = true
    }

    /// The title row, the buttons and the hairline.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let side = Self.buttonSide
        let top = ((Self.titleRow - side) / 2).rounded()
        close.frame = CGRect(x: width - FabricMetric[.headerTrailing] - side, y: top, width: side, height: side)
        more.frame = CGRect(x: close.frame.minX - Self.buttonGap - side, y: top, width: side, height: side)
        let titleSize = title.fittingSize
        title.frame = CGRect(
            x: FabricMetric[.headerLeading], y: ((Self.titleRow - titleSize.height) / 2).rounded(),
            width: min(titleSize.width, max(more.frame.minX - 8 - FabricMetric[.headerLeading], 0)), height: titleSize.height)
        hairline.frame = CGRect(x: 0, y: Self.titleRow, width: width, height: 1)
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
            more.contentTintColor = FabricColor.color(.headerGlyph)
            close.contentTintColor = FabricColor.color(.headerGlyph)
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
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
        case .gap, .daySeparator: true
        default: false
        }
    }
}
