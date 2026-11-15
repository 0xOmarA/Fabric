package import AppKit
internal import FabricStrings

/// The profile panel's call split button (DESIGN.md 3.13.3, the Person kind): one outlined profile button, 30 pt, radius 8,
/// `cardBackground` with a 1 pt `controlEdge`, holding the call segment and, while a call can be placed, the chevron
/// segment after a 1 pt `controlEdge` hairline, 16 pt tall, as the header's call split button holds its two (3.7.2, 3.25.1). It follows
/// the window's call facts, the header's own state:
///
/// | State | Call segment | Chevron |
/// |-------|--------------|---------|
/// | A call can be placed | Slack's headphones, "Call": places a voice call | opens the call menu |
/// | Placing is refused (power, offline, a call elsewhere) | as above, disabled | disabled |
/// | A call rings for the user | Slack's headphones, "Join": answers it | absent |
/// | A call is under way | Slack's headphones, "Show Call": brings its window forward | absent |
///
/// The glyph is Slack's outlined headphones (`SlackGlyph.headphones`) in every state, as on every other call surface
/// (the header's button, the docked bar, the call window's title, the invitation's Join); SF's phone is never drawn.
///
/// The call segment sends `.call` (the header's call segment); the chevron calls `onMenu` with itself, under which the
/// window pops the header's call menu up.
package final class DetailsCallSplitButton: NSView {
    /// The chevron segment's width.
    package static let chevronWidth: CGFloat = 24

    /// The call segment.
    package let call: DetailsPillButton
    /// The chevron segment, which opens the call menu.
    package let chevron = DetailsSplitChevron()
    /// The state drawn.
    package private(set) var item: CallToolbarItem
    /// Pops the call menu up under the chevron.
    package var onMenu: (@MainActor (NSButton) -> Void)?
    /// The hairline between the segments.
    private let divider = CALayer()
    /// The edge.
    private let edge = InsideEdgeLayer()

    /// A split button drawing `item`.
    package init(item: CallToolbarItem) {
        self.item = item
        call = DetailsPillButton(symbol: .headphones, title: L10n.detailsCall(), outlined: false, size: .profile)
        call.drawnGlyph = Self.headphones()
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: DetailsMetrics.profileButtonHeight))
        wantsLayer = true
        layer?.cornerRadius = DetailsMetrics.profileButtonRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(divider)
        layer?.addSublayer(edge)
        chevron.toolTip = L10n.headerCallOptions()
        chevron.setVoiceOverLabel(L10n.headerCallOptions())
        chevron.target = self
        chevron.action = #selector(chevronClicked(_:))
        addSubview(call)
        addSubview(chevron)
        apply(item)
    }

    /// Split buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Draws `item`: the call segment's symbol, title and enablement, and the chevron while a call can be placed.
    package func apply(_ item: CallToolbarItem) {
        self.item = item
        switch item {
        case .menu(let enablement):
            call.label = L10n.detailsCall()
            call.setVoiceOverLabel(L10n.detailsCall())
            call.isEnabled = enablement == .enabled
            chevron.isHidden = false
            chevron.isEnabled = enablement == .enabled
        case .hidden:
            call.label = L10n.detailsCall()
            call.setVoiceOverLabel(L10n.detailsCall())
            call.isEnabled = false
            chevron.isHidden = false
            chevron.isEnabled = false
        case .join(let join):
            let title = join.purpose == .answer ? L10n.headerJoinCall() : L10n.headerShowCall()
            call.label = title
            call.setVoiceOverLabel(title)
            call.isEnabled = join.enablement == .enabled
            chevron.isHidden = true
        }
        needsLayout = true
    }

    /// Slack's outlined headphones at the pill's 16 pt glyph width.
    static func headphones() -> NSImage {
        SlackGlyph.headphones.image(width: glyphWidth, label: "")
    }

    /// The headphones' width in the pill, the width of the pill's other symbols.
    package static let glyphWidth: CGFloat = 16

    /// The split's width: the call segment's, and the chevron's while it is drawn.
    package var fittingWidth: CGFloat {
        call.fittingWidth + (chevron.isHidden ? 0 : Self.chevronWidth)
    }

    /// Places the segments and the hairline, and colours the split.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let callWidth = chevron.isHidden ? bounds.width : max(0, bounds.width - Self.chevronWidth)
        call.frame = CGRect(x: 0, y: 0, width: callWidth, height: bounds.height)
        chevron.frame = CGRect(x: callWidth, y: 0, width: Self.chevronWidth, height: bounds.height)
        chevron.contentTintColor = FabricColor.resolved(chevron.isEnabled ? .bodyText : .disabledGlyph, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        divider.isHidden = chevron.isHidden
        divider.frame = CGRect(x: callWidth - 0.5, y: 6, width: 1, height: max(0, bounds.height - 12))
        divider.backgroundColor = FabricColor.resolved(.controlEdge, in: appearance).color.cgColor
        edge.place(in: bounds, radius: DetailsMetrics.profileButtonRadius, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The chevron: the call menu under it.
    @objc private func chevronClicked(_ sender: NSButton) {
        onMenu?(sender)
    }
}

/// The call split button's chevron segment: `chevron.down` with no fill at rest, `rowHover` while hovered where a click
/// reaches it and a step darker while pressed (C35's header buttons, C67's plain look), the pointing hand over it while it
/// is enabled; a disabled chevron shows neither. Only its layer's fill changes on a hover or a press.
package final class DetailsSplitChevron: NSButton, PointerHoverable {
    /// The hover: only where the pointer is over the segment and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the segment acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the segment.
    package private(set) var isHovered = false {
        didSet {
            if isHovered != oldValue {
                applyFill()
            }
        }
    }
    /// Whether the mouse is down on the segment.
    package private(set) var isPressed = false {
        didSet {
            if isPressed != oldValue {
                applyFill()
            }
        }
    }

    /// A chevron segment.
    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = FabricSymbol.image(SymbolUse(.chevronDown, 9, .semibold))
        wantsLayer = true
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The state the segment draws: pressed over hovered over rest; a disabled segment stays at rest.
    package var lookState: ContentButtonState {
        guard isEnabled else {
            return .rest
        }
        return isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
    }

    /// The cell's tracking highlights or unhighlights the segment: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// A segment turned off drops its look.
    override package var isEnabled: Bool {
        didSet { applyFill() }
    }

    /// The fill follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    /// Sets the layer's fill for the state.
    private func applyFill() {
        HoverWork.lookChanges += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = ContentButtonLook.fill(of: .plain, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
        CATransaction.commit()
    }
}
