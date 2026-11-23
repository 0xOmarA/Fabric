package import AppKit
package import FabricComponents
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
package final class DetailsCallSplitButton: ProfileSplitAction {
    /// The chevron segment's width.
    package static let chevronWidth = ProfileSplitActionMetrics.menuWidth

    /// The call segment.
    package let call: DetailsPillButton
    /// The chevron segment, which opens the call menu.
    package let chevron: DetailsSplitChevron
    /// The state drawn.
    package private(set) var item: CallToolbarItem
    /// Pops the call menu up under the chevron.
    package var onMenu: (@MainActor (NSButton) -> Void)?
    /// A split button drawing `item`.
    package init(item: CallToolbarItem) {
        self.item = item
        let call = DetailsPillButton(symbol: .headphones, title: L10n.detailsCall(), outlined: false, size: .profile)
        let chevron = DetailsSplitChevron()
        self.call = call
        self.chevron = chevron
        call.drawnGlyph = Self.headphones()
        let edge = InsideEdgeLayer()
        super.init(primary: call, menu: chevron, edge: edge, placeEdge: { rect, radius, width, colour in
            edge.place(in: rect, radius: radius, width: width, colour: colour)
        }) { native in
            let appearance = DesignAppearance(native)
            return (FabricColor.resolved(.cardBackground, in: appearance).color, FabricColor.resolved(.controlEdge, in: appearance).color)
        }
        chevron.target = self
        chevron.action = #selector(chevronClicked(_:))
        apply(item)
    }

    /// Split buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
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
    package static let glyphWidth = PillActionMetrics.symbolSide

    /// The split's width: the call segment's, and the chevron's while it is drawn.
    package var fittingWidth: CGFloat {
        call.fittingWidth + (chevron.isHidden ? 0 : Self.chevronWidth)
    }

    /// The chevron: the call menu under it.
    @objc private func chevronClicked(_ sender: NSButton) {
        onMenu?(sender)
    }
}

/// The native menu segment, on the C67 button's plain face.
package final class DetailsSplitChevron: ContentButtonView, PointerHoverable {
    /// Pointer reach decides the hover plate.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// A pointing hand while the menu can open.
    package let pointerHand = PointerHand()

    /// The measured menu segment with the current semantic palette.
    init() {
        let metrics = ContentButtonMetrics(
            height: ProfileSplitActionMetrics.height, radius: 0, padding: 0, outlineWidth: 0, fixedWidth: ProfileSplitActionMetrics.menuWidth)
        let icon = FabricSymbol.image(SymbolUse(.chevronDown, PillActionMetrics.menuSize.width, .semibold))
        super.init(.icon(icon, L10n.headerCallOptions()), metrics: metrics, palette: ContentButtonPalette { native, state, enabled in
            let appearance = DesignAppearance(native)
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: .plain, in: ContentButtonState(state), appearance: appearance),
                ink: FabricColor.resolved(enabled ? .bodyText : .disabledGlyph, in: appearance).color)
        })
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Segments are installed in code.
    package required init?(coder: NSCoder) { nil }

    /// Resolves the pointer's reach using the native action.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The current look for the existing profile callers.
    package var lookState: ContentButtonState { ContentButtonState(faceState) }
}
