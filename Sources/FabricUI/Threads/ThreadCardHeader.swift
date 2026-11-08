package import AppKit
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54, Slack's thread pane header, `gallery-2026-11/…channel-thread`,
/// `threads/002`): 78 pt with a hard edge, so it lines up with the conversation's header. Its 44 pt title row holds
/// "Thread" in 18 pt Black, as the conversation's title, and, trailing, one 28 pt glass capsule with ⋯ and close in 30 pt
/// cells; a `hairline` runs under it. Like Slack's, it names no room: the thread is the open conversation's.
package final class ThreadCardHeader: NSView {
    /// The header's height.
    package static let height = FabricMetric[.headerHeight]
    /// The title row's height.
    package static let titleRow: CGFloat = 44
    /// The capsule's height.
    package static let capsuleHeight = FabricMetric[.headerCapsule]
    /// A capsule cell's width.
    package static let cellWidth: CGFloat = 30

    /// Where the close button goes.
    package var onClose: () -> Void = {}
    /// Where ⋯ goes, with the button.
    package var onMore: (NSView) -> Void = { _ in }
    /// "Thread".
    private let title = NSTextField(labelWithString: L10n.threadCardTitle())
    /// The room's glyph.
    private let glyph = NSImageView()
    /// The room's name.
    private let roomName = NSTextField(labelWithString: "")
    /// The capsule's container.
    private let capsules = NSGlassEffectContainerView()
    /// The capsule.
    private let capsule = NSGlassEffectView()
    /// ⋯.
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
        roomName.font = FabricFont.font(.headerSubtitle)
        roomName.lineBreakMode = .byTruncatingTail
        glyph.imageScaling = .scaleNone
        for (button, symbol, label) in [(more, SymbolName.ellipsis, L10n.threadCardMore()), (close, .xmark, L10n.threadCardClose())] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.image = FabricSymbol.image(SymbolUse(symbol, 13.5))
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
        }
        more.action = #selector(morePressed(_:))
        close.action = #selector(closePressed(_:))
        let inner = NSView()
        inner.addSubview(more)
        inner.addSubview(close)
        capsule.contentView = inner
        capsule.cornerRadius = Self.capsuleHeight / 2
        if #available(macOS 27.0, *) {
            capsule.effectIsInteractive = true
        }
        let capsuleContent = NSView()
        capsuleContent.addSubview(capsule)
        capsules.spacing = 0
        capsules.contentView = capsuleContent
        hairline.wantsLayer = true
        for view in [title, glyph, roomName, capsules, hairline] as [NSView] {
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

    /// Shows the header of `content`'s thread; the room's glyph and name stay hidden, as Slack's header shows neither.
    package func show(_ content: ThreadCardContent) {
        roomName.stringValue = content.roomName
        let symbol: SymbolName =
            switch content.kind {
            case .channel: .number
            case .privateRoom: .lock
            }
        glyph.image = FabricSymbol.image(SymbolUse(symbol, 12.5))
        glyph.isHidden = true
        roomName.isHidden = true
        needsLayout = true
    }

    /// The title row, the room row, the capsule and the hairline.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let titleSize = title.fittingSize
        title.frame = CGRect(x: 16, y: (Self.titleRow - titleSize.height) / 2 + 4, width: titleSize.width, height: titleSize.height)
        let capsuleWidth = Self.cellWidth * 2 + 4
        let capsuleFrame = CGRect(x: width - 12 - capsuleWidth, y: (Self.titleRow - Self.capsuleHeight) / 2 + 4, width: capsuleWidth, height: Self.capsuleHeight)
        capsules.frame = capsuleFrame
        capsules.contentView?.frame = capsules.bounds
        capsule.frame = capsules.bounds
        more.frame = CGRect(x: 2, y: 0, width: Self.cellWidth, height: Self.capsuleHeight)
        close.frame = CGRect(x: 2 + Self.cellWidth, y: 0, width: Self.cellWidth, height: Self.capsuleHeight)
        let rowTop = Self.titleRow
        let rowHeight = Self.height - Self.titleRow
        glyph.frame = CGRect(x: 16, y: rowTop + (rowHeight - 16) / 2 - 4, width: 14, height: 16)
        let nameSize = roomName.fittingSize
        roomName.frame = CGRect(x: glyph.frame.maxX + 4, y: rowTop + (rowHeight - nameSize.height) / 2 - 4, width: max(width - glyph.frame.maxX - 20, 0), height: nameSize.height)
        hairline.frame = CGRect(x: 0, y: Self.height - 1, width: width, height: 1)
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
            roomName.textColor = FabricColor.color(.metaText)
            glyph.contentTintColor = FabricColor.color(.metaText)
            more.contentTintColor = FabricColor.color(.glassLabel)
            close.contentTintColor = FabricColor.color(.glassLabel)
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
        }
    }

    /// ⋯ was pressed.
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
