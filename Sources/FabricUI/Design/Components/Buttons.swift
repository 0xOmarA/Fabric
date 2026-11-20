package import AppKit

/// Placement of button titles beside text.
extension NSButton {
    /// The title's first baseline measured down from the top of the button.
    var contentTitleBaselineFromTop: CGFloat {
        let titleRect = cell?.titleRect(forBounds: bounds) ?? bounds
        let top = isFlipped ? titleRect.minY - bounds.minY : bounds.maxY - titleRect.maxY
        return top + firstBaselineOffsetFromTop
    }
}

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
/// current appearance, with `rowHover` while the pointer is over it and one step more while it is pressed (a filled
/// button darkens a step on hover and two while pressed, `ContentButtonLook`), and the pointing hand where a click on
/// it acts. Keyboard focus is the system's ring.
///
/// ```swift
/// let retry = ContentButton(title: "Try Again", style: .smallOutlined)
/// let send = ContentButton(title: "Send Request", style: .green)    // the sheet's default button
/// ```
package final class ContentButton: NSButton, PointerHoverable {
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.isHovered = hovered
    }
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
    /// Whether the button is pressed: the cell's tracking highlights it while the mouse is down on it.
    package private(set) var isPressed = false {
        didSet { applyLook() }
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// Sends the button's action for VoiceOver and reports whether the target handled it.
    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else {
            return false
        }
        return sendAction(action, to: target)
    }

    /// The state the button draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }
    /// The role of the title or symbol: the style's, or `metaText` for a quiet symbol such as C37's close button.
    package let ink: ColourRole
    /// The 1 pt `controlEdge`, drawn inside the bounds.
    private let edge = InsideEdgeLayer()
    /// The title's font: the style's, or the one the button was made with (a banner's Lato Bold action).
    package let titleFont: NSFont

    /// A text button of `style`, its title in `font` (the style's when nil).
    package init(title: String, style: ContentButtonStyle, font: NSFont? = nil) {
        self.style = style
        ink = style.ink
        titleFont = font ?? style.font
        super.init(frame: .zero)
        self.title = title
        configure()
    }

    /// A symbol-only plain button in `ink`, labelled for VoiceOver and the tooltip.
    package init(symbol: SymbolUse, label: String, ink: ColourRole = ContentButtonStyle.plain.ink) {
        style = .plain
        self.ink = ink
        titleFont = ContentButtonStyle.plain.font
        super.init(frame: .zero)
        title = ""
        image = FabricSymbol.image(symbol)
        imagePosition = .imageOnly
        setVoiceOverLabel(label)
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
        layer?.addSublayer(edge)
        font = titleFont
        if style == .green {
            keyEquivalent = "\r"
        }
        let size = intrinsicContentSize
        setFrameSize(size)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
        applyLook()
    }

    /// The title's width plus the padding, at the style's height; a plain button is square.
    override package var intrinsicContentSize: NSSize {
        guard style != .plain else {
            return NSSize(width: style.height, height: style.height)
        }
        return NSSize(width: (attributedTitle.size().width + 2 * style.padding).rounded(.up), height: style.height)
    }

    /// Places the edge along the new bounds.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyLook()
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
        layer?.backgroundColor = ContentButtonLook.fill(of: style, in: lookState, appearance: appearance)?.cgColor
        layer?.borderWidth = 0
        edge.place(in: bounds, radius: style.radius, width: style.hasEdge ? 1 : 0, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        let ink = FabricColor.resolved(ink, in: appearance).color
        contentTintColor = ink
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: titleFont, .foregroundColor: ink, .paragraphStyle: Self.centred])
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

/// What a content button draws in each state (DESIGN C67): outlined and plain buttons fill `rowHover` while hovered and
/// that fill once more while pressed; filled buttons (green, destructive) darken their fill a step on hover and two while
/// pressed, as the lead's decision for Slack's primary buttons asks (2026-11-13).
nonisolated package enum ContentButtonLook {
    /// How much darker a filled button gets per step.
    package static let filledStep: CGFloat = 0.1

    /// The fill of `style` in `state`, in `appearance`; nil where the button has none.
    package static func fill(of style: ContentButtonStyle, in state: ContentButtonState, appearance: DesignAppearance) -> NSColor? {
        switch (style, state) {
        case (_, .rest):
            return style.fill.map { FabricColor.resolved($0, in: appearance).color }
        case (.outlined, .hovered), (.smallOutlined, .hovered), (.plain, .hovered):
            return FabricColor.resolved(.rowHover, in: appearance).color
        case (.outlined, .pressed), (.smallOutlined, .pressed), (.plain, .pressed):
            let hover = FabricColor.resolved(.rowHover, in: appearance).color
            return hover.withAlphaComponent(min(1, hover.alphaComponent * 2))
        case (.green, _), (.destructive, _):
            let base = style.fill.map { FabricColor.resolved($0, in: appearance).color } ?? .clear
            let steps: CGFloat = state == .pressed ? 2 : 1
            return base.blended(withFraction: filledStep * steps, of: .black) ?? base
        }
    }
}

/// A content button's state as it draws.
nonisolated package enum ContentButtonState: Sendable, Hashable, CaseIterable {
    /// At rest.
    case rest
    /// The pointer is over it where a click reaches it.
    case hovered
    /// The mouse is down on it.
    case pressed
}

/// A system push button tinted through `bezelColor` with a colour role (C38's full page: the one `primaryGreen` push
/// button [D44]). The role is kept, so the bezel re-resolves when the appearance changes and the render sidecar can
/// record which role tints it: offscreen the system does not draw the tint (2.9.11), so the sidecar is where it shows.
package final class TintedPushButton: NSButton {
    /// The role the bezel takes.
    package let bezelRole: ColourRole
    /// The display options' contrast: the bezel takes the role's increased-contrast value under Increase Contrast
    /// (`primaryGreen` #006249, 2.6.12, 2.9.9). A change re-resolves the bezel, as an appearance change does.
    package var contrast: ContrastSetting {
        didSet {
            if contrast != oldValue {
                applyTint()
            }
        }
    }

    /// A push button titled `title` at `size`, its bezel in `bezelRole`.
    package init(title: String, size: NSControl.ControlSize, bezelRole: ColourRole, contrast: ContrastSetting = .standard) {
        self.bezelRole = bezelRole
        self.contrast = contrast
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        controlSize = size
        applyTint()
        sizeToFit()
        pointerHand.install(on: self)
    }

    /// The pointing hand where a click on the button acts; the system draws its hover and pressed bezel.
    package let pointerHand = PointerHand()

    /// Buttons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the bezel colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    /// The appearance the bezel's colour resolves in.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// Sets the bezel colour from the role in the current appearance and contrast.
    private func applyTint() {
        bezelColor = FabricColor.resolved(bezelRole, in: designAppearance).color
    }
}
