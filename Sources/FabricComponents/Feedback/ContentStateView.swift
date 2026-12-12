public import AppKit

/// C38's empty, failed and blocked content on the measured card, sidebar and whole-page placements.
open class ContentStateView: NSView {
    /// A blocking state occupies the card and removes the covered content from drawing and keyboard navigation.
    @MainActor
    package struct BlockingSlot {
        /// The card containing the replaceable content.
        private let view: NSView
        /// The normal content of the card.
        private let body: NSView

        /// The slot covers a view inside the card and places the blocking state over the card itself.
        package init(view: NSView, body: NSView) {
            self.view = view
            self.body = body
        }

        /// Hides the normal content immediately, even if the blocking state is still being prepared.
        package func show(_ page: NSView?) {
            body.isHidden = true
            guard let page else { return }
            page.frame = view.bounds
            page.autoresizingMask = [.width, .height]
            page.isHidden = false
            view.addSubview(page)
        }

        /// Restores the normal content when the blocking state clears.
        package func dismiss(_ page: NSView?) {
            page?.removeFromSuperview()
            body.isHidden = false
        }
    }

    /// The placement determines fit, spacing and action alignment. The host supplies the visible facts.
    nonisolated package enum Placement: Sendable {
        /// An ordinary empty, failed or explanatory card.
        case card
        /// A card anchored at the height used by Pins.
        case upperCard
        /// A centered empty card with a decorative emoji.
        case emojiCard
        /// A list-pane state with vertically stacked actions.
        case sidebar
        /// Slack's empty sidebar find (`sidebar-text-filter-no-results`): its words and button in a column 32 pt inside
        /// the rows' 8 pt sides and under the list's top, the button 16 pt under the words' 22.5 pt line.
        case sidebarFind
        /// An account lock or an unavailable store.
        case blockingPage
        /// Slack's empty page (Drafts & sent): its title and words on adjoining lines, centred in the field, and its button
        /// under them.
        case emptyPage

        /// Inset from the placement's left and right edges.
        fileprivate var inset: CGFloat {
            switch self {
            case .card, .upperCard, .emojiCard, .emptyPage: 16
            case .sidebar, .blockingPage: ContentStateView.sidebarInset
            case .sidebarFind: ContentStateView.sidebarFindSide
            }
        }

        /// Maximum text measure. The sidebar uses its full available measure.
        fileprivate var maximumWidth: CGFloat {
            switch self {
            case .card, .upperCard, .emojiCard: ContentStateView.cardMeasure
            case .sidebar, .sidebarFind: .greatestFiniteMagnitude
            case .blockingPage, .emptyPage: ContentStateView.blockingMeasure
            }
        }

        /// Space from an illustration to the first line.
        fileprivate var titleGap: CGFloat {
            switch self {
            case .emojiCard: ContentStateView.emojiGap
            case .sidebar, .sidebarFind: 10
            case .blockingPage: 16
            case .emptyPage: 8
            case .card, .upperCard: 0
            }
        }

        /// Space between the title, explanation and optional subsequent lines.
        fileprivate var detailGap: CGFloat {
            switch self {
            case .sidebar, .sidebarFind: 6
            case .emptyPage: 7.5
            case .card, .upperCard, .emojiCard, .blockingPage: 8
            }
        }

        /// The gap from the final description to the offered actions.
        fileprivate var actionGap: CGFloat {
            switch self {
            case .sidebar: 12
            case .sidebarFind: ContentStateView.sidebarFindGap + ContentStateView.sidebarFindHalfLeading
            case .blockingPage: 20
            case .card, .upperCard, .emojiCard: 16
            case .emptyPage: 16.5
            }
        }

        /// The stack is centered, top-aligned or anchored in the upper part of the card.
        fileprivate func top(height: CGFloat, contentHeight: CGFloat, anchor: CGFloat) -> CGFloat {
            switch self {
            case .sidebar: inset
            case .sidebarFind: ContentStateView.sidebarFindPadding + ContentStateView.sidebarFindHalfLeading
            case .upperCard: max((height * anchor - contentHeight / 2).rounded(), inset)
            case .card, .emojiCard, .blockingPage, .emptyPage: ((height - contentHeight) / 2).rounded()
            }
        }

        /// Native proposal until the host supplies its bounds.
        fileprivate func initialSize(hasIllustration: Bool) -> CGSize {
            switch self {
            case .card, .upperCard, .emojiCard: CGSize(width: 480, height: 200)
            case .sidebar, .sidebarFind: CGSize(width: 260, height: hasIllustration ? 260 : 120)
            case .blockingPage, .emptyPage: CGSize(width: 800, height: 600)
            }
        }
    }

    /// The maximum center-card measure.
    nonisolated package static let cardMeasure: CGFloat = 360
    /// The maximum blocking-page measure.
    nonisolated package static let blockingMeasure: CGFloat = 420
    /// The gap between the Threads emoji and caption.
    nonisolated package static let emojiGap: CGFloat = 12
    /// A sidebar status starts this far from the header and edges.
    nonisolated package static let sidebarInset: CGFloat = 24
    /// Slack's empty find's padding above its words (`container__QSsd8`'s 32 pt).
    nonisolated package static let sidebarFindPadding: CGFloat = 32
    /// Slack's empty find's words and button keep this far from the pane's sides: its 32 pt padding inside the rows'
    /// 8 pt sides.
    nonisolated package static let sidebarFindSide: CGFloat = 40
    /// The gap Slack's empty find keeps between its words' line and its button.
    nonisolated package static let sidebarFindGap: CGFloat = 16
    /// The room Slack's 22.5 pt line keeps above and below its 15 pt words, to whole points: the words' own line is
    /// placed instead of Slack's taller one.
    nonisolated package static let sidebarFindHalfLeading: CGFloat = 2
    /// Fraction of height to the midpoint of a Pins card's stack.
    nonisolated package static let upperAnchor: CGFloat = 0.26
    /// Between controls in either an action row or a vertical list.
    private static let controlSpacing: CGFloat = 8

    /// An optional decorative image or emoji.
    private let illustration: NSView?
    /// The heading when the state has one.
    private let heading: NSView?
    /// The sentences explaining the current state.
    private let details: [NSView]
    /// The offered controls. No space is reserved for an absent action.
    private let controls: [NSButton]
    /// The host selects a measured semantic placement before installation.
    package var statePlacement: Placement {
        didSet { needsLayout = true }
    }
    /// Fraction of height to the midpoint of an upper card's stack.
    package var upperShare = ContentStateView.upperAnchor {
        didSet { needsLayout = true }
    }
    /// Minimum space above an upper card's copy when controls share the same field.
    package var reservedTop: CGFloat = 0 {
        didSet { if reservedTop != oldValue { needsLayout = true } }
    }

    /// Hosts provide the resolved artwork, labels, and controls. This view measures and presents the whole state.
    package init(
        placement: Placement, spokenText: String, illustration: NSView? = nil, heading: NSView? = nil,
        details: [NSView] = [], actions: [NSButton] = []
    ) {
        self.statePlacement = placement
        self.illustration = illustration
        self.heading = heading
        self.details = details
        self.controls = actions
        super.init(frame: CGRect(origin: .zero, size: placement.initialSize(hasIllustration: illustration != nil)))
        illustration?.setAccessibilityElement(false)
        (illustration as? NSControl)?.cell?.setAccessibilityElement(false)
        [illustration, heading].compactMap { $0 }.forEach(addSubview)
        details.forEach(addSubview)
        actions.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spokenText)
    }

    /// Sets the actual string and paragraph alignment used for a card or notice.
    package static func styledText(_ text: String, attributes: [NSAttributedString.Key: Any], alignment: NSTextAlignment) -> NSAttributedString {
        var styled = attributes
        let paragraph = (styled[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.alignment = alignment
        styled[.paragraphStyle] = paragraph
        return NSAttributedString(string: text, attributes: styled)
    }

    /// `text` with its last two words joined by a no-break space, so a wrapped sentence never leaves one word alone on
    /// its last line ("here.", V2N-4); a text of one or two words stays as it is.
    package static func keepingLastWordsTogether(_ text: String) -> String {
        guard text.split(separator: " ").count >= 3, let last = text.range(of: " ", options: .backwards) else {
            return text
        }
        return text.replacingCharacters(in: last, with: "\u{00A0}")
    }

    /// A wrapping and non-selectable text field in the given presentation role.
    package static func makeLabel(_ text: NSAttributedString, lines: Int = 0, alignment: NSTextAlignment = .center) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text.string)
        label.attributedStringValue = text
        label.alignment = alignment
        label.maximumNumberOfLines = lines
        label.isSelectable = false
        label.lineBreakMode = .byWordWrapping
        return label
    }

    /// A centered decorative emoji with the measured C38 type.
    package static func makeEmoji(_ emoji: String, font: NSFont) -> NSTextField {
        let field = NSTextField(labelWithString: emoji)
        field.font = font
        field.alignment = .center
        return field
    }

    /// A decorative symbol whose colour continues to resolve for its effective appearance.
    package static func makeIllustration(_ image: NSImage?, color: NSColor) -> NSImageView {
        let illustration = NSImageView(image: image ?? NSImage())
        illustration.contentTintColor = color
        return illustration
    }

    /// Applies a new contrast to existing styled text and retains its type and paragraph attributes.
    package static func recolour(_ label: NSTextField, ink: NSColor) {
        let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
        text.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
    }

    /// Sets an untinted push button's destructive text using the host's current semantic colour.
    package static func recolourDestructiveButton(_ button: NSButton, title: String, ink: NSColor) {
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: ink])
    }

    /// States require resolved presentation data.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Uses top-left coordinates in each of the measured placements.
    override public var isFlipped: Bool { true }

    /// One sized child in the text and action stack.
    private struct Part {
        /// The actual view hosted by the state.
        let view: NSView
        /// The measure used for placement.
        let size: CGSize
        /// Space before this child.
        let gap: CGFloat
    }

    /// Uses the same vertical flow for the centered cards, top-aligned sidebar and blocking page.
    override public func layout() {
        super.layout()
        let placement = statePlacement
        // Give the search message a readable measure before spending 40 pt per side on padding.
        let inset = placement == .sidebarFind ? min(placement.inset, max(12, (bounds.width - 176) / 2)) : placement.inset
        let width = min(placement.maximumWidth, max(bounds.width - 2 * inset, 0))
        var parts: [Part] = []
        if let illustration {
            parts.append(part(illustration, width: width, gap: 0))
        }
        if let heading {
            parts.append(part(heading, width: width, gap: parts.isEmpty ? 0 : placement.titleGap))
        }
        for detail in details {
            parts.append(part(detail, width: width, gap: parts.isEmpty ? 0 : placement.detailGap))
        }
        let verticalActions = placement == .sidebar || placement == .sidebarFind
        if verticalActions {
            for (index, control) in controls.enumerated() {
                var size = control.fittingSize
                if placement == .sidebarFind { size.width = min(size.width, width) }
                parts.append(Part(view: control, size: size, gap: index == 0 ? placement.actionGap : Self.controlSpacing))
            }
        }
        let rowHeight = verticalActions || controls.isEmpty ? 0 : placement.actionGap + (controls.map(\.frame.height).max() ?? 0)
        var totalHeight = parts.reduce(rowHeight) { $0 + $1.gap + $1.size.height }
        // Keep the call to action reachable when a short window or wrapped translation crowds out the art.
        if placement == .emptyPage, let illustration, let art = parts.first {
            illustration.isHidden = totalHeight + 2 * placement.inset > bounds.height || art.size.width > width
            if illustration.isHidden {
                parts.removeFirst()
                totalHeight -= art.size.height
                if let first = parts.first {
                    totalHeight -= first.gap
                    parts[0] = Part(view: first.view, size: first.size, gap: 0)
                }
            }
        }
        var y = placement.top(height: bounds.height, contentHeight: totalHeight, anchor: upperShare)
        if placement == .upperCard { y = max(y, reservedTop) }
        for part in parts {
            y += part.gap
            let height = placement == .card || placement == .upperCard ? part.size.height.rounded(.up) : part.size.height
            let size = CGSize(width: part.size.width, height: height)
            part.view.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height
        }
        if !verticalActions && !controls.isEmpty {
            placeActionRow(top: y + placement.actionGap)
        }
    }

    /// Each placement measures its text in the same width it draws.
    private func part(_ view: NSView, width: CGFloat, gap: CGFloat) -> Part {
        guard let label = view as? NSTextField else {
            return Part(view: view, size: view.fittingSize, gap: gap)
        }
        let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let measured: CGSize
        switch statePlacement {
        case .card, .upperCard:
            measured = CGSize(width: width, height: size.height)
        case .emojiCard, .emptyPage:
            measured = CGSize(width: width, height: size.height.rounded(.up))
        case .blockingPage, .sidebar, .sidebarFind:
            measured = CGSize(width: min(width, size.width.rounded(.up)), height: size.height.rounded(.up))
        }
        return Part(view: view, size: measured, gap: gap)
    }

    /// Keeps a native control's fitting width and centers the ordered action row.
    private func placeActionRow(top: CGFloat) {
        let width = controls.map(\.frame.width).reduce(0, +) + CGFloat(max(0, controls.count - 1)) * Self.controlSpacing
        var x = ((bounds.width - width) / 2).rounded()
        for control in controls {
            control.frame.origin = CGPoint(x: x, y: top)
            x += control.frame.width + Self.controlSpacing
        }
    }
}
