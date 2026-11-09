package import AppKit
internal import FabricStrings

/// The profile panel's call split button (DESIGN.md 3.13.3, the Person kind): one outlined profile button, 30 pt, radius 8,
/// `cardBackground` with a 1 pt `controlEdge`, holding the call segment and, while a call can be placed, the chevron
/// segment after a 1 pt `controlEdge` hairline, 16 pt tall, as the header's call split button holds its two (3.7.2, 3.25.1). It follows
/// the window's call facts, the header's own state:
///
/// | State | Call segment | Chevron |
/// |-------|--------------|---------|
/// | A call can be placed | `phone`, "Call": places a voice call | opens the call menu |
/// | Placing is refused (power, offline, a call elsewhere) | as above, disabled | disabled |
/// | A call rings for the user | `phone.fill`, "Join": answers it | absent |
/// | A call is under way | `phone.fill`, "Show Call": brings its window forward | absent |
///
/// The call segment sends `.call` (the header's call segment); the chevron calls `onMenu` with itself, under which the
/// window pops the header's call menu up.
package final class DetailsCallSplitButton: NSView {
    /// The chevron segment's width.
    package static let chevronWidth: CGFloat = 24

    /// The call segment.
    package let call: DetailsPillButton
    /// The chevron segment, which opens the call menu.
    package let chevron = NSButton()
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
        call = DetailsPillButton(symbol: .phone, title: L10n.detailsCall(), outlined: false, size: .profile)
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: DetailsMetrics.profileButtonHeight))
        wantsLayer = true
        layer?.cornerRadius = DetailsMetrics.profileButtonRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(divider)
        layer?.addSublayer(edge)
        chevron.isBordered = false
        chevron.title = ""
        chevron.imagePosition = .imageOnly
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 9, .semibold))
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
            call.symbol = .phone
            call.label = L10n.detailsCall()
            call.setVoiceOverLabel(L10n.detailsCall())
            call.isEnabled = enablement == .enabled
            chevron.isHidden = false
            chevron.isEnabled = enablement == .enabled
        case .hidden:
            call.symbol = .phone
            call.label = L10n.detailsCall()
            call.setVoiceOverLabel(L10n.detailsCall())
            call.isEnabled = false
            chevron.isHidden = false
            chevron.isEnabled = false
        case .join(let join):
            call.symbol = .phoneFill
            let title = join.purpose == .answer ? L10n.headerJoinCall() : L10n.headerShowCall()
            call.label = title
            call.setVoiceOverLabel(title)
            call.isEnabled = join.enablement == .enabled
            chevron.isHidden = true
        }
        needsLayout = true
    }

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
