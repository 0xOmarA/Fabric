package import AppKit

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

/// A borderless button showing one symbol, as the composer's tools, the formatting cells and the reply row's ✕ are:
/// the symbol in a colour role, on an optional pressed fill.
package final class ComposerSymbolButton: NSButton {
    /// The symbol's colour role.
    package var tint: ColourRole {
        didSet { refreshTint() }
    }
    /// Whether the cell shows its pressed fill (Aa while the formatting row shows, a format covering the selection).
    package var isOn = false {
        didSet { needsDisplay = true }
    }
    /// The pressed fill's corner radius.
    package var pressedRadius: CGFloat = 6

    /// A button showing `symbol` in `tint`, labelled `label` for VoiceOver and its tooltip.
    package init(symbol: SymbolUse, tint: ColourRole, label: String, tooltip: String? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(symbol)
        setButtonType(.momentaryChange)
        toolTip = tooltip ?? label
        setAccessibilityLabel(label)
        wantsLayer = true
        refreshTint()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the tint for the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
    }

    /// The layer draws the pressed fill under the symbol.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// The pressed fill, then the symbol.
    override package func updateLayer() {
        super.updateLayer()
        guard let layer else {
            return
        }
        layer.cornerRadius = pressedRadius
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = isOn ? FabricColor.color(.glassFill).cgColor : nil
        }
    }

    /// The symbol's colour.
    private func refreshTint() {
        contentTintColor = FabricColor.color(tint)
    }
}

/// The composer's Send (DESIGN.md 3.11.7): a 40 x 28 pt capsule with `paperplane.fill` 15 pt, filled `primaryGreen` with a
/// white glyph exactly when Return would send, otherwise the glyph in `disabledGlyph` on no fill. It is drawn by the
/// composer's own layer inside the glass, so it reads as part of the composer's one surface and never as glass on glass.
package final class ComposerSendButton: NSButton {
    /// Whether Return would send, which tints the capsule.
    package var isTinted = false {
        didSet {
            guard isTinted != oldValue else {
                return
            }
            refresh()
        }
    }

    /// An untinted Send.
    package init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(SymbolUse(.paperplaneFill, 15))
        setButtonType(.momentaryChange)
        wantsLayer = true
        refresh()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the colours for the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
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
            layer.backgroundColor = isTinted ? FabricColor.color(.primaryGreen).cgColor : nil
        }
    }

    /// The glyph's colour and the capsule.
    private func refresh() {
        contentTintColor = FabricColor.color(isTinted ? .onPrimary : .disabledGlyph)
        setAccessibilityEnabled(isTinted)
        needsDisplay = true
    }
}

/// A text button of a bar in the composer's place ([C60]): a 28 pt capsule, filled `primaryGreen` with a white title for
/// the bar's one forward action, or `glassFill` with the label colour for the others.
package final class ComposerBarButton: NSButton {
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
        setAccessibilityLabel(title)
        refreshTitle()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The capsule's width for its title.
    package var capsuleWidth: CGFloat {
        let titleWidth = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13)]).width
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
            string: title, attributes: [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: colour, .paragraphStyle: paragraph])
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
