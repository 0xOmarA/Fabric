package import AppKit
package import FabricComponents
internal import FabricStrings

/// A view with its origin at the top left, as the composer's geometry is stated.
package class ComposerFlippedView: NSView {
    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}

/// A view whose layer is filled with a colour role at a corner radius, resolved again when the appearance changes: the
/// composer's fill rows, the + circle's disc and the pressed fill of a cell.
package class ComposerFillView: ComposerFlippedView {
    /// The fill's role; `nil` draws no fill.
    package var fill: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The 1 pt edge's role; `nil` draws none.
    package var edge: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The corner radius.
    package var radius: CGFloat {
        didSet { needsDisplay = true }
    }

    /// A fill of `fill` at `radius`.
    package init(fill: ColourRole?, radius: CGFloat, edge: ColourRole? = nil) {
        self.fill = fill
        self.radius = radius
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The layer draws the fill.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Resolves the roles in the view's appearance.
    override package func updateLayer() {
        guard let layer else {
            return
        }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = fill.map { FabricColor.color($0).cgColor }
            layer.borderColor = edge.map { FabricColor.color($0).cgColor }
        }
        layer.borderWidth = edge == nil ? 0 : 1
    }
}

/// Supplies theme roles, pointer reach and the shell keyboard policy to the kit's composer icon action.
package final class ComposerSymbolButton: ComposerIconAction, PointerHoverable {
    /// The glyph and indicator's themed ink.
    package var tint: ColourRole {
        didSet { setInk(FabricColor.color(tint)) }
    }
    /// A pressed cell's themed fill.
    package var pressedFill: ColourRole = .glassFill {
        didSet { needsDisplay = true }
    }
    /// Watches the button's actual hit target.
    private let pointerHover = PointerHover()
    /// The pointer's shape for this hit target.
    package let pointerCursor = PointerCursor()
    /// The shell's cursor route keeps its native cursor rects in sync.
    private let pointerHand = PointerHand()

    /// Installs the measured icon action with its localized label and shell key stop.
    package init(symbol: SymbolUse, tint: ColourRole, label: String, tooltip: String? = nil) {
        self.tint = tint
        super.init(
            image: FabricSymbol.image(symbol), ink: FabricColor.color(tint),
            label: VoiceOverText.withoutKeys(label), tooltip: tooltip ?? label)
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        plateColour = { [weak self] plate in
            switch plate {
            case .pressed, .selected, .selectedInactive: self.map { FabricColor.color($0.pressedFill) }
            case .hovered: FabricColor.color(.rowHover)
            case .rest, .disabled: nil
            }
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Icon actions are installed in code.
    package required init?(coder: NSCoder) { nil }

    /// Tracks the actual hit target and drops hover while the pointer is elsewhere.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
        if hovered {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }
}

/// The window's Send adapter supplies theme roles, pointing-hand feedback, and the shell's key loop.
package final class ComposerSendButton: ComposerSendAction {
    /// Supplies the hand when the pointer reaches the button.
    private let pointerHand = PointerHand()

    /// The glyph shared by conversation and thread Send actions.
    private static let plane = FabricSymbol.image(SymbolUse(.paperplaneFill, ComposerToolbarMetrics.glyphSize)).map(rightPointingPlane)

    /// Registers the shared Send face with the host window's input policy.
    package init() {
        super.init(image: Self.plane, label: L10n.composerSend()) { appearance, ready in
            let design = DesignAppearance(appearance)
            return ContentButtonColours(
                fill: ready ? FabricColor.resolved(.primaryGreen, in: design).color : nil,
                ink: FabricColor.resolved(ready ? .onPrimary : .composerGlyphIdle, in: design).color)
        }
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self)
    }

    /// The Send action is attached in code.
    package required init?(coder: NSCoder) { nil }
}

/// Where the focus came from when the field took it: Tab, Shift-Tab and F6 are the keyboard's ways in; a click, a
/// keystroke that forwards typing from the transcript, or the app placing the focus are not.
nonisolated package enum ComposerFocusSource {
    /// The key codes of Tab and F6.
    private static let keys: Set<UInt16> = [48, 97]

    /// Whether `event` moved the focus by keyboard navigation.
    package static func isKeyboard(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else {
            return false
        }
        return keys.contains(event.keyCode)
    }
}

/// A band across the top of the message box (DESIGN.md 3.11.8): Slack's toolbar band (`composerBand`, none in dark, as
/// Slack draws its toolbar), with a 1 pt `composerEdge` rule along the bottom when it is a context row, which Slack
/// attaches to its box the same way.
package class ComposerBandView: ComposerFillView {
    /// The rule along the bottom.
    private let rule = ComposerFillView(fill: .composerEdge, radius: 0)

    /// A band, ruled underneath when `ruled`.
    package init(ruled: Bool) {
        super.init(fill: .composerBand, radius: 0)
        rule.isHidden = !ruled
        addSubview(rule)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The rule along the bottom edge.
    override package func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
}

/// A text button of a bar in the composer's place ([C60]): a 28 pt capsule, filled `primaryGreen` with a white title for
/// the bar's one forward action, or `glassFill` with the label colour for the others.
package final class ComposerBarButton: KeyStopButton {
    /// Whether this is the bar's one forward action.
    package let isForward: Bool
    /// The capsule's height.
    package static let height: CGFloat = 28
    /// The title's inset on each side.
    private static let padding: CGFloat = 14

    /// A button titled `title`, forward or plain.
    package init(title: String, forward: Bool) {
        isForward = forward
        super.init(frame: .zero)
        isBordered = false
        self.title = title
        setButtonType(.momentaryPushIn)
        font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        wantsLayer = true
        setVoiceOverLabel(title)
        refreshTitle()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The capsule's width for its title.
    package var capsuleWidth: CGFloat {
        let titleWidth = (title as NSString).size(withAttributes: [.font: font ?? FabricFont.font(.barText)]).width
        return (titleWidth + 2 * Self.padding).rounded(.up)
    }

    /// Re-resolves the colours for the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTitle()
    }

    /// The layer draws the capsule.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// The capsule's fill.
    override package func updateLayer() {
        super.updateLayer()
        guard let layer else {
            return
        }
        layer.cornerRadius = bounds.height / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = FabricColor.color(isForward ? .primaryGreen : .glassFill).cgColor
            layer.borderColor = FabricColor.color(.hairline).cgColor
        }
        layer.borderWidth = isForward ? 0 : 1
    }

    /// The title in white on the forward action, the label colour otherwise.
    private func refreshTitle() {
        let colour = FabricColor.color(isForward ? .onPrimary : .glassLabel)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: font ?? FabricFont.font(.barText), .foregroundColor: colour, .paragraphStyle: paragraph])
        needsDisplay = true
    }
}

/// A bar that takes the composer's place, size and glass when sending isn't possible ([C60]): it tells the composer's
/// surface how tall it is at a width.
@MainActor
package protocol ComposerReplacementBar: NSView {
    /// The bar's height at `width`: 44 pt for a one-line caption, 64 pt when it wraps.
    func barHeight(forWidth width: CGFloat) -> CGFloat
}
