package import AppKit
package import FabricComponents
internal import FabricStrings

/// The top-down native host used by the composer's existing adapters.
package typealias ComposerFlippedView = FlippedContainerView

/// Resolves the app's composer colours for the kit's shared plate.
package class ComposerFillView: ComposerSurfacePlate {
    /// The app role for the plate's background.
    package var fill: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The app role for its optional inside border.
    package var edge: ColourRole? {
        didSet { needsDisplay = true }
    }
    /// The radius in the placement's design tokens.
    package var radius: CGFloat {
        get { plateRadius }
        set { plateRadius = newValue }
    }

    /// Installs the caller's theme roles and measured radius.
    package init(fill: ColourRole?, radius: CGFloat, edge: ColourRole? = nil) {
        self.fill = fill
        self.edge = edge
        super.init(radius: radius) { (nil, nil) }
        colours = { [weak self] in
            (self?.fill.map { FabricColor.color($0) }, self?.edge.map { FabricColor.color($0) })
        }
    }

    /// Plates are installed in code.
    package required init?(coder: NSCoder) { nil }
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
package final class ComposerSendButton: ComposerSendAction, PointerHoverable {
    /// Supplies the hand when the pointer reaches the button, only while the draft can be sent (B-121).
    package let pointerHand = PointerHand()
    /// Watches the button's actual hit target, as the tool buttons do, so the real pointer reaches the hover face
    /// (B-112).
    package let pointerHover = PointerHover()

    /// The glyph shared by conversation and thread Send actions.
    private static let plane = FabricSymbol.image(SymbolUse(.paperplaneFill, ComposerToolbarMetrics.glyphSize)).map { rightPointingPlane($0) }

    /// Registers the shared Send face with the host window's input policy.
    package init(labeled: Bool = false) {
        super.init(image: Self.plane, label: L10n.composerSend(), titleFont: labeled ? ContentButtonStyle.outlined.font : nil) { appearance, ready, state in
            let design = DesignAppearance(appearance)
            return ContentButtonColours(
                fill: ready ? ContentButtonLook.fill(of: .green, in: ContentButtonState(state), appearance: design) : nil,
                ink: FabricColor.resolved(ready ? .onPrimary : labeled ? .composerPlaceholder : .composerGlyphIdle, in: design).color)
        }
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self) { [weak self] in
            guard let self else { return false }
            return self.isEnabled && self.isTinted
        }
        pointerHover.install(on: self)
    }

    /// The pointer came onto or left the button's hit target: the face follows; it shows hover only while sendable.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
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
        rule.frame = CGRect(x: 0, y: bounds.height - ComposerFieldMetrics.edge, width: bounds.width, height: ComposerFieldMetrics.edge)
    }
}

/// The replacement bar's compact C60 capsule uses the kit's native text action.
package final class ComposerBarButton: ContentButtonView {
    /// Whether this moves the replacement state forward.
    package let isForward: Bool
    /// The capsule height in the replacement bar.
    package static let height = ComposerTextActionMetrics.height
    /// Adopts the shell's pointer reach.
    private let pointerHand = PointerHand()

    /// Creates the themed primary or ordinary replacement action.
    package init(title: String, forward: Bool) {
        isForward = forward
        let edge = InsideEdgeLayer()
        let font = FabricFont.font(size: ComposerTextActionMetrics.titleSize, weight: .semibold, design: .standard)
        let metrics = ContentButtonMetrics(
            height: Self.height, radius: Self.height / 2, padding: ComposerTextActionMetrics.capsulePadding,
            outlineWidth: forward ? 0 : ComposerFieldMetrics.edge)
        // A disabled action looks disabled (an invitation's Join on its way keeps its buttons in place, unusable): the
        // primary takes the disabled primary's fill and title, an ordinary one its label at half strength.
        let palette = ContentButtonPalette { appearance, _, enabled in
            let design = DesignAppearance(appearance)
            let fill: ColourRole = forward ? (enabled ? .primaryGreen : .primaryDisabledFill) : .glassFill
            let ink = forward
                ? FabricColor.resolved(enabled ? .onPrimary : .primaryDisabledText, in: design).color
                : FabricColor.resolved(.glassLabel, in: design).color.withAlphaComponent(enabled ? 1 : 0.4)
            return ContentButtonColours(
                fill: FabricColor.resolved(fill, in: design).color, ink: ink,
                edge: forward ? nil : FabricColor.resolved(.hairline, in: design).color, keepsInkWhenDisabled: true)
        }
        super.init(
            .title(title, font), metrics: metrics, edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: palette
        )
        setButtonType(.momentaryPushIn)
        setVoiceOverLabel(title)
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self)
    }

    /// The replacement bar builds its actions in code.
    package required init?(coder: NSCoder) { nil }

    /// The native title and capsule padding determine the measured width.
    package var capsuleWidth: CGFloat { intrinsicContentSize.width }
}

/// A bar that takes the composer's place, size and glass when sending isn't possible ([C60]): it tells the composer's
/// surface how tall it is at a width.
@MainActor
package protocol ComposerReplacementBar: NSView {
    /// The bar's height at `width`: 44 pt for a one-line caption, 64 pt when it wraps.
    func barHeight(forWidth width: CGFloat) -> CGFloat
}
