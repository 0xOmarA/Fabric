package import AppKit

/// Where the rows with an unread mention lie relative to the visible rows (DESIGN.md 3.4.8).
nonisolated package enum UnreadMentionsDirection: Sendable, Equatable {
    /// A row with an unread mention lies below the visible rows: "↓ Unread mentions".
    case below
    /// Every such row lies above them: "↑ Unread mentions".
    case above

    /// The direction of the mention rows `rows` (table rows) for the visible rows `visible`; nil when none is out of
    /// view, so the capsule shows only while a mention is scrolled away.
    package static func of(mentionRows rows: [Int], visible: Range<Int>) -> UnreadMentionsDirection? {
        if rows.contains(where: { $0 >= visible.upperBound }) {
            return .below
        }
        if rows.contains(where: { $0 < visible.lowerBound }) {
            return .above
        }
        return nil
    }

    /// The nearest out-of-view mention row in this direction.
    package func nearest(of rows: [Int], visible: Range<Int>) -> Int? {
        switch self {
        case .below: rows.filter { $0 >= visible.upperBound }.min()
        case .above: rows.filter { $0 < visible.lowerBound }.max()
        }
    }
}

/// The "Unread mentions" capsule ([C34]'s list capsule, 3.4.8): a 28 pt glass capsule centred at the bottom of the
/// list pane, 8 pt above it, with `arrow.down` or `arrow.up` before the words, its glass tinted with the count pills'
/// lilac as Slack's capsule is (`sidebar/041`, `sidebar/042`). A click scrolls the nearest row with an unread mention
/// into view and leaves the selection alone. The pointing hand shows over it, and keyboard focus draws the system's ring
/// along the capsule's shape (3.32.5: glass controls take the system ring along their shape), from the button over it
/// (the native button supplied by the host).
package final class UnreadMentionsCapsule: GlassJumpCapsule {
    /// The visible caption.
    private let caption: String
    /// The direction shown.
    package private(set) var direction = UnreadMentionsDirection.below
    /// Resolves the direction's artwork from the app's symbols.
    private let symbol: (UnreadMentionsDirection) -> NSImage?
    /// The direction name, including for assistive technology.
    private let spoken: (UnreadMentionsDirection) -> String
    /// Resolves both ink and the tint against the current display appearance.
    private let palette: (NSAppearance, Bool) -> (fill: NSColor, ink: NSColor)
    /// The additional contrast preference injected by the current window.
    private var increasedContrast = false
    /// An opaque tint covers the glass when Reduce Transparency is on.
    private var reducesTransparency = false
    /// The space between the capsule and the pane's bottom.
    package static let bottomGap: CGFloat = 8
    /// The sidebar capsule's height.
    package var height: CGFloat { pillHeight }

    /// A capsule whose native button retains the host's keyboard and pointer routes.
    package init(
        caption: String, font: NSFont, height: CGFloat, button: NSButton,
        symbol: @escaping (UnreadMentionsDirection) -> NSImage?, spoken: @escaping (UnreadMentionsDirection) -> String,
        palette: @escaping (NSAppearance, Bool) -> (fill: NSColor, ink: NSColor)
    ) {
        self.caption = caption
        self.symbol = symbol
        self.spoken = spoken
        self.palette = palette
        super.init(font: font, height: height, symbolPosition: .left, button: button)
        show(.below)
    }

    /// Capsules are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The caption shown now (tests read it back).
    package private(set) var shownCaption = ""

    /// Shows `direction` with the mentions caption.
    package func show(_ direction: UnreadMentionsDirection) {
        show(direction, caption: caption, spoken: spoken(direction))
    }

    /// Shows `direction` with `text` and the spoken `label`, as the list does for unread conversations without a
    /// mention ("Unread messages", C-421).
    package func show(_ direction: UnreadMentionsDirection, caption text: String, spoken label: String) {
        self.direction = direction
        shownCaption = text
        let colours = appearanceColours
        show(text: text, symbol: symbol(direction), spoken: label, toolTip: label, ink: colours.ink, fill: colours.fill)
    }

    /// Repaints with the window's own display options, including the injected gallery options.
    package func showDisplayOptions(increasedContrast: Bool, reducesTransparency: Bool) {
        self.increasedContrast = increasedContrast
        self.reducesTransparency = reducesTransparency
        restyle()
    }

    /// The list's lilac count palette used on the glass and, in Reduce Transparency, as a solid fill.
    private var appearanceColours: (fill: NSColor, ink: NSColor) {
        let colours = palette(effectiveAppearance, increasedContrast)
        return (colours.fill.withAlphaComponent(reducesTransparency ? 1 : 0.92), colours.ink)
    }

    /// Repaints the caption and glass from the current sidebar palette.
    private func restyle() {
        let colours = appearanceColours
        restyle(ink: colours.ink, fill: colours.fill)
    }

    /// Draws the same capsule outline used by the native button's keyboard focus mask.
    package static func fillFocusMask(in rect: NSRect) {
        let radius = rect.height / 2
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Re-resolves the tint and the ink in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

/// The list pane's host of the "Unread mentions" capsule (DESIGN.md 3.4.8, 5.5): a clear view as large as the capsule
/// that names the `list-capsule-host` region, the one place on the list pane where glass may sit, so the capsule is
/// glass in a host and never glass inside the pane's content (`GlassAudit`). It draws nothing and passes no click of its
/// own: the capsule fills it.
package final class UnreadMentionsCapsuleHost: NSView {
    /// The identifier that names the region (`fabric.design.<region>`).
    package static let identifier = NSUserInterfaceItemIdentifier("fabric.design.list-capsule-host")

    /// An empty host.
    package init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        setAccessibilityElement(false)
    }

    /// Hosts are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}
