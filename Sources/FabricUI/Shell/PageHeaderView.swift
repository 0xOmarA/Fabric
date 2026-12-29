package import FabricComponents
package import AppKit
internal import FabricStrings

/// The header of a page shown in the conversation card's place, as Slack's view header draws one with a title alone (its
/// Threads view, the reference Slack, 2026-12-05): 49 pt on the card's background, the title in the conversation header's
/// 18 pt Black and Slack's body ink (`bodyText`), its words 18 pt in and its baseline 31.5 pt down, over the 1 pt
/// `paneDivider` line along the bottom, which Slack draws as an inset shadow inside the 49 pt. VoiceOver reads the title
/// as the page's heading.
package final class PageHeaderView: FlippedProgrammaticView {
    /// The header's height, its bottom line included.
    package static let height = PageHeaderMetrics.height
    /// The title's words from the leading edge: the conversation header's.
    package static let titleInset = FabricMetric.headerLeading
    /// The space a label leaves before its words, which its frame stands back by.
    private static let labelPadding: CGFloat = 2

    package let title: NSTextField
    /// A thread update can be reached without covering any part of the list.
    package var threadJump: ThreadReplyJump? {
        didSet {
            oldValue?.removeFromSuperview()
            if let threadJump { addSubview(threadJump) }
            needsLayout = true
        }
    }
    /// Whether the header draws its bottom line; a page whose tab strip draws one leaves it out, as Slack's Drafts & sent.
    package var showsBottomLine = true {
        didSet { needsDisplay = true }
    }
    /// The title's words from the leading edge; Activity's header stands them closer than the conversation header's.
    package var titleLeading = PageHeaderView.titleInset {
        didSet { needsLayout = true }
    }
    /// The top of the title's 22.5 pt line, for a header taller than its title band; nil centres the title.
    package var titleLineTop: CGFloat? {
        didSet { needsLayout = true }
    }

    /// A header titled `title`.
    package init(title: String) {
        self.title = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        self.title.font = FabricFont.font(.headerTitle)
        self.title.textColor = FabricColor.color(.bodyText)
        self.title.lineBreakMode = .byTruncatingTail
        self.title.setAccessibilityRole(.staticText)
        self.title.setAccessibilityLabel(title)
        addSubview(self.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    /// The fill and the bottom line, in the current appearance.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        bounds.fill()
        if showsBottomLine {
            FabricColor.color(.paneDivider).setFill()
            bottomLine.fill(using: .sourceOver)
        }
    }

    /// The 1 pt line along the bottom, inside the header (tests read it back).
    package var bottomLine: NSRect {
        let thickness = PageHeaderMetrics.lineThickness
        return NSRect(x: 0, y: bounds.height - thickness, width: bounds.width, height: thickness)
    }

    /// Centers one line in the band or in a caller-supplied 22.5 pt line box, mirrored in a right-to-left language.
    override package func layout() {
        super.layout()
        let height = ceil(title.intrinsicContentSize.height)
        let start = titleLeading - Self.labelPadding
        let button = threadJump?.place(end: bounds.width - start, centre: bounds.midY, available: bounds.width - 2 * start - 100) ?? 0
        LayoutMirror(self).apply(to: [threadJump].compactMap { $0 })
        let width = max(bounds.width - 2 * start - button, 0)
        let x = userInterfaceLayoutDirection == .rightToLeft ? bounds.width - start - width : start
        title.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .natural
        let y = titleLineTop.map { $0 + (22.5 - height) / 2 } ?? (bounds.height - height).rounded(.up) / 2
        title.frame = NSRect(x: x, y: y, width: width, height: height)
    }

    /// Redraws the fill and the line in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Same destination and feedback in the room and account-wide thread headers.
package final class ThreadReplyJump: FormButton {
    package let above: Bool
    private let label = L10n.threadNewReplies()
    private var fullWidth: CGFloat = 0

    package init(above: Bool) {
        self.above = above
        super.init(title: L10n.threadNewReplies(), style: .plain, font: FormKit.helpFont, ink: .link)
        let arrow = above ? JumpPillKind.unreadAbove : .newBelow
        if let icon = FabricSymbol.image(arrow.symbol) { leadingGlyph = (icon, 12, 3) }
        setVoiceOverLabel(label)
        toolTip = label
        fullWidth = max(32, intrinsicContentSize.width + 12)
    }

    package required init?(coder: NSCoder) { nil }

    @discardableResult
    func place(end: CGFloat, centre: CGFloat, available: CGFloat) -> CGFloat {
        let compact = fullWidth > available
        let width = compact ? CGFloat(32) : fullWidth
        let words = compact ? "" : label
        if title != words { title = words }
        frame = NSRect(x: end - width, y: centre - 15, width: width, height: 30)
        return width + 8
    }
}
