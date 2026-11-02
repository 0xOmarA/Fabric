package import AppKit

/// The buttons Fabric draws in sheets, cards and other content (DESIGN.md C67), on borderless `NSButton`s with the
/// system font. Glass buttons are only where 2.9.2 puts glass; these are content and never glass.
nonisolated package enum ContentButtonStyle: Sendable, Hashable, CaseIterable {
    /// Outlined (secondary): 28 pt, radius 6, 1 pt `controlEdge` on `cardBackground`, 13 pt Semibold, 12 pt padding.
    case outlined
    /// Small outlined: 22 pt, radius 5, 12 pt Semibold, 8 pt padding, for inline actions (Try Again, local notices).
    case smallOutlined
    /// Green (primary): the outlined shape filled `primaryGreen`, the title in `onPrimary`; the default button.
    case green
    /// Destructive: the shape filled `destructiveFill`, the title in `onPrimary`; never the default where the action
    /// cannot be undone.
    case destructive
    /// Plain: a symbol with no bezel, a `rowHover` fill while hovered, radius 6.
    case plain

    /// The button's height.
    package var height: CGFloat {
        switch self {
        case .outlined, .green, .destructive: 28
        case .smallOutlined: 22
        case .plain: 20
        }
    }

    /// The corner radius.
    package var radius: CGFloat {
        switch self {
        case .smallOutlined: 5
        case .outlined, .green, .destructive, .plain: 6
        }
    }

    /// The horizontal padding.
    package var padding: CGFloat {
        switch self {
        case .outlined, .green, .destructive: 12
        case .smallOutlined: 8
        case .plain: 0
        }
    }

    /// The title's size and weight.
    package var font: NSFont {
        switch self {
        case .smallOutlined: FabricFont.font(size: 12, weight: .semibold, design: .standard)
        case .outlined, .green, .destructive, .plain: FabricFont.font(size: 13, weight: .semibold, design: .standard)
        }
    }

    /// The fill role, nil where the button has none at rest.
    package var fill: ColourRole? {
        switch self {
        case .outlined, .smallOutlined: .cardBackground
        case .green: .primaryGreen
        case .destructive: .destructiveFill
        case .plain: nil
        }
    }

    /// The title's role.
    package var ink: ColourRole {
        switch self {
        case .outlined, .smallOutlined, .plain: .bodyText
        case .green, .destructive: .onPrimary
        }
    }

    /// Whether the button draws the 1 pt `controlEdge`.
    package var hasEdge: Bool {
        self == .outlined || self == .smallOutlined
    }
}

/// A content button of C67: a borderless `NSButton` whose layer draws the style's fill, edge and radius in the
/// current appearance, with `rowHover` while the pointer is over it. Keyboard focus is the system's ring.
///
/// ```swift
/// let retry = ContentButton(title: "Try Again", style: .smallOutlined)
/// let send = ContentButton(title: "Send Request", style: .green)    // the sheet's default button
/// ```
package final class ContentButton: NSButton {
    /// The style.
    package let style: ContentButtonStyle
    /// The display options' contrast, which Fabric's own colours follow.
    package var contrast: ContrastSetting = .standard {
        didSet { applyLook() }
    }
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet { applyLook() }
    }

    /// A text button of `style`.
    package init(title: String, style: ContentButtonStyle) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        configure()
    }

    /// A symbol-only plain button, labelled for VoiceOver and the tooltip.
    package init(symbol: SymbolUse, label: String) {
        style = .plain
        super.init(frame: .zero)
        title = ""
        image = FabricSymbol.image(symbol)
        imagePosition = .imageOnly
        setAccessibilityLabel(label)
        toolTip = label
        configure()
    }

    /// Buttons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The style's metrics and the hover area.
    private func configure() {
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        font = style.font
        if style == .green {
            keyEquivalent = "\r"
        }
        let size = intrinsicContentSize
        setFrameSize(size)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        applyLook()
    }

    /// The title's width plus the padding, at the style's height; a plain button is square.
    override package var intrinsicContentSize: NSSize {
        guard style != .plain else {
            return NSSize(width: style.height, height: style.height)
        }
        return NSSize(width: (attributedTitle.size().width + 2 * style.padding).rounded(.up), height: style.height)
    }

    /// Hover starts.
    override package func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    /// Hover ends.
    override package func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The appearance the button's own colours resolve in.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// Applies the fill, edge, radius and title colour.
    private func applyLook() {
        let appearance = designAppearance
        layer?.cornerRadius = style.radius
        layer?.cornerCurve = .continuous
        let fill: ColourRole? = isHovered && (style.hasEdge || style == .plain) ? .rowHover : style.fill
        layer?.backgroundColor = fill.map { FabricColor.resolved($0, in: appearance).color.cgColor }
        layer?.borderWidth = style.hasEdge ? 1 : 0
        layer?.borderColor = style.hasEdge ? FabricColor.resolved(.controlEdge, in: appearance).color.cgColor : nil
        let ink = FabricColor.resolved(style.ink, in: appearance).color
        contentTintColor = ink
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: style.font, .foregroundColor: ink, .paragraphStyle: Self.centred])
    }

    /// A centred paragraph.
    private static let centred: NSParagraphStyle = centredParagraph()

    /// Builds the centred paragraph.
    private static func centredParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        return paragraph
    }
}
