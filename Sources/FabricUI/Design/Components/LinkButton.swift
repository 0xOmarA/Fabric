package import AppKit
package import FabricComponents
internal import FabricTextLayout

/// Adapts the native C41 link to Fabric's palette, window Keyboard Navigation and reach-tested pointer tracking.
package final class ContentLinkButton: KeyStopButton, PointerHoverable {
    /// The hover when a click would reach the link.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// The shared link state and drawing.
    private let presentation: LinkButtonPresentation
    /// The link's theme or fixed colour role.
    package let ink: PaintRole
    /// C36 links stay underlined at rest. C41 links wait for the pointer.
    package var underline: LinkUnderline {
        didSet { presentation.setUnderlinedAtRest(underline == .always, on: self) }
    }
    /// The display contrast used to resolve the title and symbol.
    package var contrast: ContrastSetting = .standard {
        didSet { presentation.setInk(Self.colour(ink, contrast: contrast), on: self) }
    }
    /// The optional symbol used to indicate a menu or another destination.
    package let trailingSymbol: SymbolUse?

    /// A link titled `title` in its measured `font` and `ink` role.
    package init(
        title: String, font: NSFont = ContentLinkButton.standardFont, ink: PaintRole = .fixed(.link), underline: LinkUnderline = .onHover,
        trailingSymbol: SymbolUse? = nil, takesFirstClick: Bool = true, role: LinkButtonPresentation.Role = .content
    ) {
        self.ink = ink
        self.underline = underline
        self.trailingSymbol = trailingSymbol
        presentation = LinkButtonPresentation(
            font: font, showsUnderlineAtRest: underline == .always, role: role, ink: Self.colour(ink, contrast: .standard), trailingImage: { colour in
                trailingSymbol.flatMap { FabricSymbol.image($0, hierarchicalColour: colour) }
            })
        super.init(frame: .zero)
        presentation.install(on: self, title: title, reach: takesFirstClick ? .local : .shared)
        pointerHover.install(on: self)
    }

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The default C41 font is 13 pt regular.
    package static let standardFont = FabricFont.font(size: 13, weight: .regular, design: .standard)
    /// The font used to measure the whole link title.
    package var titleFont: NSFont { presentation.titleFont }
    /// Whether an enabled link is under the pointer in its reachable area.
    package var isHovered: Bool { presentation.isHovered }
    /// Whether a pointer press started on the link.
    package var isPressed: Bool { presentation.isPressed }
    /// When the link is a row, its containing surface shares the same feedback.
    var faceChanged: ((ContentLinkButton) -> Void)?
    /// The visible underline policy for this state.
    package var isUnderlined: Bool { presentation.isUnderlined }

    /// Projects the host's reachable pointer region to the kit link.
    package func pointerHoverChanged(_ hovered: Bool) {
        presentation.setHovered(hovered, on: self)
        faceChanged?(self)
    }

    /// Drops cancelled pointer state and redraws the native title.
    override package var isEnabled: Bool {
        didSet {
            presentation.updateAvailability(on: self)
            faceChanged?(self)
        }
    }

    /// Shows the press on the title until the native mouse-up reaches the view.
    override package func mouseDown(with event: NSEvent) {
        presentation.beginPress(on: self)
        faceChanged?(self)
    }

    override package func mouseDragged(with event: NSEvent) {
        if isPressed, !receivesClick(at: event.locationInWindow) { cancelPress() }
    }

    func cancelPress() {
        pointerHover.reset()
        presentation.setNativePress(false, on: self)
        pointerHoverChanged(false)
    }

    /// Forwards a pointer release for the link's reach and native target-action.
    override package func mouseUp(with event: NSEvent) {
        guard !isHiddenOrHasHiddenAncestor, receivesClick(at: event.locationInWindow) else {
            cancelPress()
            return
        }
        presentation.releasePress(on: self, at: event.locationInWindow)
        faceChanged?(self)
    }

    /// The native title and optional symbol are measured together by the kit.
    override package var intrinsicContentSize: NSSize { presentation.intrinsicSize(for: self) }

    /// The title takes the link's palette in the window's effective appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        presentation.refresh(self)
    }

    /// A new native title is immediately styled by the same link state.
    override package var title: String {
        didSet { presentation.refresh(self) }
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
