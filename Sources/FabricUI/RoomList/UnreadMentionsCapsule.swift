package import AppKit
internal import FabricStrings

/// Where the rows with an unread mention lie relative to the visible rows (DESIGN.md 3.4.8).
nonisolated package enum UnreadMentionsDirection: Sendable, Equatable {
    /// A row with an unread mention lies below the visible rows: "↓ Unread mentions".
    case below
    /// Every such row lies above them: "↑ Unread mentions".
    case above

    /// The direction of the mention rows `rows` (table rows) for the visible rows `visible`; nil when none is out of
    /// view, so the capsule shows only while a mention is scrolled away.
    package static func of(mentionRows rows: [Int], visible: Range<Int>) -> UnreadMentionsDirection? {
        if rows.contains(where: { $0 >= visible.upperBound }) {
            return .below
        }
        if rows.contains(where: { $0 < visible.lowerBound }) {
            return .above
        }
        return nil
    }

    /// The nearest out-of-view mention row in this direction.
    package func nearest(of rows: [Int], visible: Range<Int>) -> Int? {
        switch self {
        case .below: rows.filter { $0 >= visible.upperBound }.min()
        case .above: rows.filter { $0 < visible.lowerBound }.max()
        }
    }
}

/// The "Unread mentions" capsule ([C34]'s list capsule, 3.4.8): a 28 pt glass capsule centred at the bottom of the
/// list pane, 8 pt above it, with `arrow.down` or `arrow.up` before the words, its glass tinted with the count pills'
/// lilac as Slack's capsule is (`sidebar/041`, `sidebar/042`). A click scrolls the nearest row with an unread mention
/// into view and leaves the selection alone. The pointing hand shows over it, and keyboard focus draws the system's ring
/// along the capsule's shape (3.32.5: glass controls take the system ring along their shape), from the button over it
/// (`UnreadMentionsCapsuleButton`).
package final class UnreadMentionsCapsule: NSGlassEffectView {
    /// The button over the capsule: it takes the click, focus and VoiceOver.
    package let button = UnreadMentionsCapsuleButton()
    /// The words.
    private let title = NSTextField(labelWithString: L10n.listUnreadMentions())
    /// The arrow before the words.
    private let arrow = NSImageView()
    /// The capsule's content: the lilac fill under the arrow and the words.
    private let content = NSView()
    /// The direction shown.
    package private(set) var direction = UnreadMentionsDirection.below
    /// The capsule's height (2.5 `jumpPill`).
    package static var height: CGFloat {
        FabricMetric[.jumpPill]
    }
    /// The space between the capsule and the pane's bottom.
    package static let bottomGap: CGFloat = 8
    /// The padding inside the capsule.
    private static let padding: CGFloat = 12
    /// The space between the arrow and the words.
    private static let arrowSpacing: CGFloat = 4

    /// A capsule pointing down.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: Self.height))
        cornerRadius = Self.height / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        content.layer?.cornerRadius = Self.height / 2
        content.layer?.cornerCurve = .continuous
        for view in [arrow, title, button] as [NSView] {
            content.addSubview(view)
        }
        contentView = content
        title.font = FabricFont.font(.jumpPill)
        title.hideFromVoiceOver()
        arrow.imageScaling = .scaleNone
        arrow.hideFromVoiceOver()
        show(.below)
    }

    /// Capsules are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `direction`.
    package func show(_ direction: UnreadMentionsDirection) {
        self.direction = direction
        arrow.image = FabricSymbol.image(SymbolUse(direction == .below ? .arrowDown : .arrowUp, 12, .semibold))
        let label = direction == .below ? L10n.a11yUnreadMentionsBelow() : L10n.a11yUnreadMentionsAbove()
        button.setVoiceOverLabel(label)
        button.toolTip = label
        restyle()
        setFrameSize(intrinsicContentSize)
        needsLayout = true
    }

    /// The capsule takes the lilac of the list's count pills (`listCountPill`, Slack's capsule over the aubergine pane in
    /// both modes) over the glass, and the words and the arrow its digits' colour (`listCountText`).
    private func restyle() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        content.layer?.backgroundColor = FabricColor.resolved(.listCountPill, in: appearance).color.withAlphaComponent(0.92).cgColor
        let ink = FabricColor.resolved(.listCountText, in: appearance).color
        title.textColor = ink
        arrow.contentTintColor = ink
    }

    /// Re-resolves the tint and the ink in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The capsule's natural size: the arrow, the spacing and the words, with the padding on both sides.
    override package var intrinsicContentSize: NSSize {
        NSSize(
            width: title.attributedStringValue.size().width.rounded(.up) + Self.arrowSpacing + (arrow.image?.size.width ?? 0) + 2 * Self.padding,
            height: Self.height)
    }

    /// Centres the arrow and the words as one line under the button.
    override package func layout() {
        super.layout()
        let words = title.attributedStringValue.size()
        let arrowSize = arrow.image?.size ?? .zero
        let width = words.width.rounded(.up) + Self.arrowSpacing + arrowSize.width
        var x = ((bounds.width - width) / 2).rounded(.down)
        arrow.frame = CGRect(x: x, y: ((bounds.height - arrowSize.height) / 2).rounded(), width: arrowSize.width, height: arrowSize.height)
        x = arrow.frame.maxX + Self.arrowSpacing
        title.frame = TextFieldPadding.frame(
            around: CGRect(x: x, y: ((bounds.height - words.height) / 2).rounded(), width: words.width.rounded(.up), height: words.height.rounded(.up)))
        button.frame = bounds
    }
}

/// The button over the "Unread mentions" capsule: it draws nothing of its own (the capsule's glass and lilac show
/// through), takes the click, the keyboard and VoiceOver, shows the pointing hand (`KeyStopButton`), and draws the
/// system's focus ring round the capsule's shape rather than round a rectangle. A borderless button with no title or
/// image draws nothing, unlike a transparent one, which also drops the ring. It acts on the first click from another
/// app: it only scrolls the list.
package final class UnreadMentionsCapsuleButton: KeyStopButton {
    /// A button the capsule sizes.
    package init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Nothing of the button's own: no bezel, title or highlight over the capsule.
    override package func draw(_ dirtyRect: NSRect) {}

    /// The ring's shape: the whole capsule.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The capsule's shape, which the system draws its focus ring round.
    override package func drawFocusRingMask() {
        Self.shape(in: bounds).fill()
    }

    /// A capsule filling `rect`.
    package static func shape(in rect: NSRect) -> NSBezierPath {
        let radius = rect.height / 2
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
}

/// The list pane's host of the "Unread mentions" capsule (DESIGN.md 3.4.8, 5.5): a clear view as large as the capsule
/// that names the `list-capsule-host` region, the one place on the list pane where glass may sit, so the capsule is
/// glass in a host and never glass inside the pane's content (`GlassAudit`). It draws nothing and passes no click of its
/// own: the capsule fills it.
package final class UnreadMentionsCapsuleHost: NSView {
    /// The identifier that names the region (`fabric.design.<region>`).
    package static let identifier = NSUserInterfaceItemIdentifier("fabric.design.list-capsule-host")

    /// An empty host.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: UnreadMentionsCapsule.height))
        identifier = Self.identifier
        setAccessibilityElement(false)
    }

    /// Hosts are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}
