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
/// the symbol in a colour role, on an optional pressed fill, with Slack's underline under Aa while the formatting bar
/// shows. Like Slack's (`composer/016`, `001`, `003`), a cell the pointer is over shows the grey square (`rowHover`) at
/// its radius, and one held down shows the pressed fill; the pointer is the pointing hand over it, as over anything a
/// click acts on. A disabled cell shows neither. A cell that is drawn but invisible (alpha 0, the attachment chip's ✕
/// until the chip is hovered or the ✕ has the keyboard) takes no click.
package final class ComposerSymbolButton: KeyStopButton, PointerHoverable {
    /// The symbol's colour role.
    package var tint: ColourRole {
        didSet { refreshTint() }
    }
    /// Whether the cell shows its pressed fill (a format covering the selection).
    package var isOn = false {
        didSet { needsDisplay = true }
    }
    /// Whether a 1 pt line runs under the symbol, as Slack underlines Aa while its formatting bar shows.
    package var isUnderlined = false {
        didSet {
            underline.isHidden = !isUnderlined
            needsLayout = true
        }
    }
    /// The pressed fill's corner radius.
    package var pressedRadius: CGFloat = 4
    /// The pressed fill's colour role.
    package var pressedFill: ColourRole = .glassFill {
        didSet { needsDisplay = true }
    }
    /// The underline.
    private let underline = ComposerFillView(fill: .composerGlyph, radius: 0)
    /// The hover, by the rule of `receivesClick(at:)`.
    private let pointerHover = PointerHover()
    /// The pointer's shape over the cell: the pointing hand while it is hovered.
    package let pointerCursor = PointerCursor()
    /// Whether the pointer is over the cell where a click would reach it.
    package private(set) var isHovered = false {
        didSet { needsDisplay = true }
    }
    /// Hears the cell taking (`true`) or giving up the keyboard focus.
    package var focusChanged: @MainActor (Bool) -> Void = { _ in }

    /// A button showing `symbol` in `tint`, its tooltip `tooltip` or `label`, read by VoiceOver as `label` without the
    /// key the tooltip names.
    package init(symbol: SymbolUse, tint: ColourRole, label: String, tooltip: String? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(symbol)
        setButtonType(.momentaryChange)
        toolTip = tooltip ?? label
        setVoiceOverLabel(VoiceOverText.withoutKeys(label))
        wantsLayer = true
        underline.isHidden = true
        addSubview(underline)
        refreshTint()
        pointerHover.install(on: self)
    }

    /// The pointer came over the cell or left it: the grey square and the pointing hand follow.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
        if hovered {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }

    /// Held down: the pressed fill follows.
    override package var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    /// Enabled or not: a disabled cell drops its hover look.
    override package var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    /// An invisible cell takes no click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue == 0 ? nil : super.hitTest(point)
    }

    /// Takes the keyboard focus and says so.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            focusChanged(true)
        }
        return became
    }

    /// Gives the keyboard focus up and says so.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusChanged(false)
        }
        return resigned
    }

    /// The fill the cell shows now: the pressed fill while held down or while its format covers the selection, the grey
    /// square while hovered, none otherwise; a disabled cell shows only its format state.
    package var shownFill: ColourRole? {
        if isOn || (isEnabled && isHighlighted) {
            return pressedFill
        }
        return isEnabled && isHovered ? .rowHover : nil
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
        let fill = shownFill
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = fill.map { FabricColor.color($0).cgColor }
        }
    }

    /// The underline 2 pt under the symbol, as wide as the symbol.
    override package func layout() {
        super.layout()
        let size = image?.size ?? .zero
        let bottom = (bounds.height + size.height) / 2
        let y = isFlipped ? bottom + 2 : bounds.height - bottom - 3
        underline.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y.rounded(), width: size.width.rounded(), height: 1)
    }

    /// The symbol's colour, and the underline's.
    private func refreshTint() {
        contentTintColor = FabricColor.color(tint)
        underline.fill = tint
    }
}

/// The composer's Send (DESIGN.md 3.11.7): the send half of Slack's split button, a 32 x 28 pt rounded rectangle (radius 4)
/// with Slack's right-pointing paper plane, filled `primaryGreen` with a white glyph exactly when Return would send,
/// otherwise the glyph in `composerGlyphIdle` on no fill. Fabric schedules no messages, so Slack's chevron half is not
/// drawn. It is drawn by the composer's own layer inside the glass, so it reads as part of the composer's one surface and
/// never as glass on glass.
package final class ComposerSendButton: KeyStopButton {
    /// Whether Return would send, which fills the button.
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
        image = Self.plane
        setButtonType(.momentaryChange)
        wantsLayer = true
        refresh()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Slack's send glyph: `paperplane.fill` turned to point right, as a template the button tints.
    private static let plane: NSImage? = FabricSymbol.image(SymbolUse(.paperplaneFill, 16)).map(pointingRight)

    /// `symbol` turned an eighth of a turn clockwise in a 20 pt square, so the paper plane points right as Slack's does.
    nonisolated private static func pointingRight(_ symbol: NSImage) -> NSImage {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: -.pi / 4)
            symbol.draw(in: CGRect(x: -symbol.size.width / 2, y: -symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// A press asked through Accessibility (VoiceOver, the rows): when Send can send at that moment it clicks and answers
    /// that it acted. AppKit's own answer reads the button again after its action, and the send it just made empties the
    /// box and so turns Send off within the press whenever a frame is drawn during it, which made AppKit answer
    /// -25205 for a press that had sent the message (the lead's row B30 on 2026-11-19, with the app's rows recording
    /// drawing every frame). Pressing a Send that cannot send answers no and does nothing, as before.
    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled, isAccessibilityEnabled() else {
            return false
        }
        performClick(nil)
        return true
    }

    /// Re-resolves the colours for the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// The layer draws the fill.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// The fill.
    override package func updateLayer() {
        super.updateLayer()
        guard let layer else {
            return
        }
        layer.cornerRadius = ComposerLayout.sendRadius
        layer.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = isTinted ? FabricColor.color(.primaryGreen).cgColor : nil
        }
    }

    /// The glyph's colour and the fill.
    private func refresh() {
        contentTintColor = FabricColor.color(isTinted ? .onPrimary : .composerGlyphIdle)
        setAccessibilityEnabled(isTinted)
        needsDisplay = true
    }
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
