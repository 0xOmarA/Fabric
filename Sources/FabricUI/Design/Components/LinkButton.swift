package import AppKit
package import FabricComponents

/// Adapts the C41 link action to palette roles, window Keyboard Navigation and reach-tested pointer tracking.
package final class ContentLinkButton: LinkButtonView, PointerHoverable {
    /// The hover when a click would reach the link.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// The cursor within that same reachable area.
    package let pointerHand = PointerHand()
    /// The link's theme or fixed colour role.
    package let ink: PaintRole
    /// C36 links stay underlined at rest. C41 links wait for the pointer.
    package var underline: LinkUnderline {
        didSet { showsUnderlineAtRest = underline == .always }
    }
    /// The display contrast used to resolve the title and symbol.
    package var contrast: ContrastSetting = .standard {
        didSet { setLinkInk(Self.colour(ink, contrast: contrast)) }
    }
    /// The optional symbol used to indicate a menu or another destination.
    package let trailingSymbol: SymbolUse?

    /// A link titled `title` in its measured `font` and `ink` role.
    package init(
        title: String, font: NSFont = ContentLinkButton.standardFont, ink: PaintRole = .fixed(.link), underline: LinkUnderline = .onHover,
        trailingSymbol: SymbolUse? = nil
    ) {
        self.ink = ink
        self.underline = underline
        self.trailingSymbol = trailingSymbol
        super.init(
            title: title, font: font, showsUnderlineAtRest: underline == .always, ink: Self.colour(ink, contrast: .standard),
            trailingImage: { colour in
                trailingSymbol.flatMap { FabricSymbol.image($0, hierarchicalColour: colour) }
            })
        KeyStopButton.installKeyNavigation(on: self)
        pointerHand.install(on: self)
        pointerHover.install(on: self)
    }

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The default C41 font is 13 pt regular.
    package static let standardFont = FabricFont.font(size: 13, weight: .regular, design: .standard)

    /// Projects the host's reachable pointer region to the kit link.
    package func pointerHoverChanged(_ hovered: Bool) {
        setLinkHovered(hovered)
    }

    /// Resolves the role in the native drawing appearance.
    private static func colour(_ ink: PaintRole, contrast: ContrastSetting) -> @MainActor () -> NSColor {
        { FabricColor.color(ink, contrast: contrast) }
    }
}

/// When a link's title is underlined.
nonisolated package enum LinkUnderline: Sendable, Hashable, CaseIterable {
    /// While the pointer reaches it, or while a press is in progress.
    case onHover
    /// At rest too, for C36 banner or sidebar links.
    case always
}
