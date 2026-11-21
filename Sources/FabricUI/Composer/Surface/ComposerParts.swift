package import AppKit
package import FabricComponents
internal import FabricStrings

/// The top-down native host used by the composer's existing adapters.
package typealias ComposerFlippedView = ComposerTopDownView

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
package final class ComposerSendButton: ComposerSendAction {
    /// Supplies the hand when the pointer reaches the button.
    private let pointerHand = PointerHand()

    /// The glyph shared by conversation and thread Send actions.
    private static let plane = FabricSymbol.image(SymbolUse(.paperplaneFill, ComposerToolbarMetrics.glyphSize)).map { rightPointingPlane($0) }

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

/// The message box's 1 pt edge at its 8 pt radius, drawn over everything inside the glass: `composerEdge`, Slack's
/// darker `composerEdgeFocused` while the field has the keyboard focus, and Slack's sky blue focus ring line
/// (`composerFocusRing`, `composer/051`) while the focus came from the keyboard. The line lies inside the glass, so the
/// glass never draws over it; the ring's halo lies outside the box (`ComposerFocusRingView`). It takes no clicks.
package final class ComposerEdgeView: ComposerFillView {
    /// Whether the field has the keyboard focus.
    package var focused = false {
        didSet { refreshEdge() }
    }
    /// Whether the focus came from the keyboard, which draws the focus ring's line.
    package var ring = false {
        didSet { refreshEdge() }
    }
    /// The edge's role at rest and while the field has the focus.
    package var roles: (resting: ColourRole, focused: ColourRole) = (.composerEdge, .composerEdgeFocused) {
        didSet { refreshEdge() }
    }

    /// An edge for an unfocused field.
    package init() {
        super.init(fill: nil, radius: ComposerLayout.radius, edge: .composerEdge)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Clicks pass to the parts under the edge.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The edge's role for the focus.
    private func refreshEdge() {
        let role: ColourRole = ring ? .composerFocusRing : focused ? roles.focused : roles.resting
        if edge != role {
            edge = role
        }
    }
}

/// The halo of Slack's keyboard focus ring round the message box (`composer/051`): 4 pt of `composerFocusHalo` outside
/// the box only, following the box's radius; the ring's 1 pt line is the box's edge (`ComposerEdgeView.ring`). It shows
/// only while the field has the focus from the keyboard.
package final class ComposerFocusRingView: ComposerFlippedView {
    /// The halo's width outside the box: Slack's 4 pt.
    package static let halo: CGFloat = 4

    /// Clicks pass to the box.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The halo, from the box's edge outward, in Slack's own sky blue whatever the system accent (`composer/051`).
    override package func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: Self.halo, dy: Self.halo)
        let halo = NSBezierPath(
            roundedRect: box.insetBy(dx: -Self.halo / 2, dy: -Self.halo / 2), xRadius: ComposerLayout.radius + Self.halo / 2,
            yRadius: ComposerLayout.radius + Self.halo / 2)
        halo.lineWidth = Self.halo
        FabricColor.color(.composerFocusHalo).setStroke()
        halo.stroke()
    }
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
        super.init(
            .title(title, font), metrics: metrics, edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            }
        ) { appearance, _, _ in
            let design = DesignAppearance(appearance)
            return ContentButtonColours(
                fill: FabricColor.resolved(forward ? .primaryGreen : .glassFill, in: design).color,
                ink: FabricColor.resolved(forward ? .onPrimary : .glassLabel, in: design).color,
                edge: forward ? nil : FabricColor.resolved(.hairline, in: design).color)
        }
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

/// The view inside the box's glass: a click that no part of the box takes (the padding round the text, the gaps of the
/// chip band, the words of the reply or notice row, which pass their clicks up) is the box's, and puts the caret in the
/// text (`clicked`). It takes the click that also brings Fabric to the front, as the text does.
package final class ComposerBoxContentView: ComposerFlippedView {
    /// Hears a click the box's parts left to it.
    package var clicked: @MainActor () -> Void = {}

    /// A click on a bare band or fill of the box (its body, a rule, the formatting bar's band, the reply or notice row's
    /// background) is the box's own, so the box's rules for clicks apply to it; a click on a control, a chip or the text
    /// goes to that part.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, hit is ComposerFillView, !(hit is ComposerChipView) else {
            return hit
        }
        return self
    }

    /// The click is the box's.
    override package func mouseDown(with event: NSEvent) {
        clicked()
    }

    /// The first click into a window of an inactive Fabric reaches the box, so it writes there at once.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// The placeholder over the empty box's first line ("Message #design-review"): drawn only, so a click on it reaches the
/// text under it and puts the caret there, as a click on Slack's placeholder does.
package final class ComposerPlaceholderLabel: NSTextField {
    /// Clicks pass through to the text.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
