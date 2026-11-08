package import AppKit
internal import FabricStrings
package import FabricPresentation

/// The thread card's header (DESIGN.md C54, Slack's thread pane header, `gallery-2026-11/…channel-thread`,
/// `threads/002`): Slack's title row only, 45 pt, with no rule under it, so the thread's root starts right below
/// (Slack's header is shorter than the conversation's and not level with it). It holds "Thread" in 18 pt Black, as the
/// conversation's title, 16 pt in, and, trailing, one 28 pt glass capsule with ⋯ and close in 30 pt cells, both centred
/// on the row. Like Slack's beside a channel, it names no room: the thread is the open conversation's.
package final class ThreadCardHeader: NSView {
    /// The header's height: Slack's title row (`gallery-2026-11/…channel-thread`: 39 px at 1.157 pt per px).
    package static let height: CGFloat = 45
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
    /// The capsule's container.
    private let capsules = NSGlassEffectContainerView()
    /// The capsule.
    private let capsule = NSGlassEffectView()
    /// ⋯.
    private let more = NSButton()
    /// Close.
    private let close = NSButton()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: Self.height))
        wantsLayer = true
        title.font = FabricFont.font(.headerTitle)
        title.setAccessibilityRole(.staticText)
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
        for view in [title, capsules] as [NSView] {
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

    /// The title and the capsule, centred on the row.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let titleSize = title.fittingSize
        title.frame = CGRect(x: 16, y: ((Self.height - titleSize.height) / 2).rounded(), width: titleSize.width, height: titleSize.height)
        let capsuleWidth = Self.cellWidth * 2 + 4
        let capsuleFrame = CGRect(x: width - 12 - capsuleWidth, y: ((Self.height - Self.capsuleHeight) / 2).rounded(), width: capsuleWidth, height: Self.capsuleHeight)
        capsules.frame = capsuleFrame
        capsules.contentView?.frame = capsules.bounds
        capsule.frame = capsules.bounds
        more.frame = CGRect(x: 2, y: 0, width: Self.cellWidth, height: Self.capsuleHeight)
        close.frame = CGRect(x: 2 + Self.cellWidth, y: 0, width: Self.cellWidth, height: Self.capsuleHeight)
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
            more.contentTintColor = FabricColor.color(.glassLabel)
            close.contentTintColor = FabricColor.color(.glassLabel)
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
