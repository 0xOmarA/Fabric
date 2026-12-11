package import AppKit
package import FabricComponents

/// The app's icon button: the kit's `IconButtonView` with the colour roles, the hover by pointer reach
/// (`PointerHover`), the pointing hand and the window's keyboard policy. Every icon button of the app is one of these
/// or, in FabricComponents, the kit view with colours its host's palette supplies.
///
/// In dark the glyph is Slack's #B9BABD, #F8F8F8 while hovered, on Slack's #E8E8E8 wash; light keeps each placement's
/// own roles.
///
/// ```swift
/// let star = IconButton(symbol: SymbolUse(.star, 16), label: L10n.headerStar())
/// star.target = self
/// star.action = #selector(toggleStar)
/// ```
package final class IconButton: IconButtonView {
    /// Who decides the hover.
    package enum Hover {
        /// The button's own `PointerHover`, active as the options say.
        case pointer(NSTrackingArea.Options)
        /// The host, which tracks the pointer itself and calls `setHovered(_:animated:)`.
        case host
    }

    /// Which key-view loop the button joins.
    package enum KeyLoop {
        /// The main window's, only with Keyboard Navigation on (`ShellWindow.keyboardNavigation`).
        case shell
        /// A dialog's, whatever Keyboard Navigation says.
        case always
    }

    /// The glyph's role at rest.
    package var tint: ColourRole {
        didSet { if tint != oldValue { recolour() } }
    }
    /// The plate's role while hovered.
    package var hoverFill: ColourRole {
        didSet { if hoverFill != oldValue { recolour() } }
    }
    /// The plate's role while pressed or on.
    package var pressedFill: ColourRole {
        didSet { if pressedFill != oldValue { recolour() } }
    }
    /// The display options' contrast the colours resolve in.
    package var contrast = ContrastSetting.standard {
        didSet { if contrast != oldValue { recolour() } }
    }
    /// Whether hover and press show a plate; a bare glyph (a link preview's Hide Preview) shows none.
    package var drawsPlate = true {
        didSet { if drawsPlate != oldValue { recolour() } }
    }
    /// Whether hover leaves the button as it rests, no plate and no brighter glyph, as Slack's bar while its editor is
    /// unfocused.
    package var ignoresHover = false {
        didSet { if ignoresHover != oldValue { recolour() } }
    }
    /// Whether Tab and ⇧Tab move along the window's key-view loop from this button, for a button whose host lies in the
    /// responder chain and would take them (the Files grid around its item bar).
    package var tabsAlongKeyLoop = false
    /// The pointer's shape for this hit target.
    package let pointerCursor = PointerCursor()
    /// The pointing hand where a click reaches the enabled button.
    package let pointerHand = PointerHand()
    /// Watches the button's actual hit target, when the button decides its own hover.
    private let pointerHover: PointerHover?
    /// The key-view loop the button joins.
    private let keyLoop: KeyLoop

    /// A button showing `symbol` in `tint`, named `label`.
    package convenience init(
        symbol: SymbolUse?, tint: ColourRole = .iconButtonGlyph, label: String, tooltip: String? = nil,
        shape: IconButtonShape = .header, hover: Hover = .pointer(.activeInKeyWindow), keyLoop: KeyLoop = .shell
    ) {
        self.init(
            image: symbol.flatMap { FabricSymbol.image($0) }, tint: tint, label: label, tooltip: tooltip, shape: shape, hover: hover,
            keyLoop: keyLoop)
    }

    /// A button showing `image` in `tint`, named `label`.
    package init(
        image: NSImage?, tint: ColourRole = .iconButtonGlyph, label: String, tooltip: String? = nil,
        shape: IconButtonShape = .header, hover: Hover = .pointer(.activeInKeyWindow), keyLoop: KeyLoop = .shell
    ) {
        self.tint = tint
        hoverFill = shape == .messageAction ? .messageActionHover : .iconButtonHover
        pressedFill = .glassFill
        self.keyLoop = keyLoop
        if case .pointer(let activity) = hover {
            pointerHover = PointerHover(activity: activity, animates: false)
        } else {
            pointerHover = nil
        }
        super.init(
            image: image, label: VoiceOverText.withoutKeys(label), tooltip: tooltip ?? label, shape: shape,
            colours: Self.colours(tint: tint, hover: hoverFill, pressed: .glassFill, contrast: .standard))
        if keyLoop == .shell {
            KeyStopButton.installShellInput(on: self, pointerHand: pointerHand)
        } else {
            pointerHand.install(on: self)
        }
        pointerHover?.install(on: self)
    }

    /// Icon buttons are built in code.
    package required init?(coder: NSCoder) { nil }

    /// A dialog's button stays in its focus cycle whatever Keyboard Navigation says.
    override package var acceptsFirstResponder: Bool {
        keyLoop == .always ? isEnabled : super.acceptsFirstResponder
    }

    /// Tab and ⇧Tab go to the next and previous key view where `tabsAlongKeyLoop` says so.
    override package func keyDown(with event: NSEvent) {
        guard tabsAlongKeyLoop, let direction = ShellWindow.tabDirection(of: event), let window = FormKit.window(of: self) else {
            super.keyDown(with: event)
            return
        }
        switch direction {
        case .forward: window.selectKeyView(following: self)
        case .backward: window.selectKeyView(preceding: self)
        }
    }

    /// An optional alternate face for actions with a distinct hover glyph.
    var hoverImage: NSImage?
    private var restingImage: NSImage?

    /// The pointer came onto or left the button's hit target.
    override package func pointerHoverChanged(_ hovered: Bool) {
        if let hoverImage, hovered != isHovered {
            if hovered { restingImage = image }
            image = hovered ? hoverImage : restingImage
        }
        setHovered(hovered)
        if hovered {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }

    /// Forgets the hover at once, for a button shown again for other content.
    package func resetHover() {
        pointerHover?.reset()
        setHovered(false, animated: false)
    }

    /// Resolves the roles into the kit's colours.
    private func recolour() {
        var resolved = Self.colours(tint: tint, hover: hoverFill, pressed: pressedFill, contrast: contrast)
        if !drawsPlate {
            resolved.hover = nil
            resolved.pressed = nil
        }
        if ignoresHover {
            resolved.hover = nil
            resolved.hoverInk = nil
        }
        colours = resolved
    }

    /// The kit colours of a placement's roles: in dark the glyph brightens to Slack's hovered ink.
    package static func colours(tint: ColourRole, hover: ColourRole, pressed: ColourRole, contrast: ContrastSetting) -> IconButtonColours {
        IconButtonColours(
            ink: FabricColor.color(.fixed(tint), contrast: contrast), hoverInk: hoverInk(rest: tint, contrast: contrast),
            hover: FabricColor.color(.fixed(hover), contrast: contrast), pressed: FabricColor.color(.fixed(pressed), contrast: contrast))
    }

    /// The hovered glyph: Slack's #F8F8F8 in dark, the resting role in light.
    package static func hoverInk(rest: ColourRole, contrast: ContrastSetting = .standard) -> NSColor {
        NSColor(name: nil) { native in
            let appearance = DesignAppearance(native, contrast: contrast)
            return FabricColor.resolved(appearance.isDark ? .iconButtonGlyphHover : rest, in: appearance).color
        }
    }

    /// The colours of an icon button whose glyph and plate come from another palette (the sidebar's theme), resolved in
    /// whichever appearance draws them.
    package static func colours(
        ink: @escaping @Sendable (NSAppearance) -> NSColor, hover: @escaping @Sendable (NSAppearance) -> NSColor
    ) -> IconButtonColours {
        IconButtonColours(ink: NSColor(name: nil, dynamicProvider: ink), hover: NSColor(name: nil, dynamicProvider: hover),
                          pressed: NSColor(name: nil, dynamicProvider: hover))
    }
}

/// The kit's icon button hears its hover from the app's `PointerHover`.
extension IconButtonView: PointerHoverable {
    /// Gives a kit button that a FabricComponents host built the app's hover by pointer reach and its pointing hand.
    package func attachPointer(activity: NSTrackingArea.Options = .activeInKeyWindow) {
        let pointer = IconButtonPointer(activity: activity)
        pointer.hover.install(on: self)
        pointer.hand.install(on: self)
        hostInstallation = pointer
    }
}

/// The hover and pointing hand `attachPointer(activity:)` gives a kit button, kept as long as the button.
@MainActor
private final class IconButtonPointer {
    /// The hover by pointer reach; the button draws its own 80 ms transition.
    let hover: PointerHover
    /// The pointing hand where a click reaches the enabled button.
    let hand = PointerHand()

    /// A hover active as `activity` says.
    init(activity: NSTrackingArea.Options) {
        hover = PointerHover(activity: activity, animates: false)
    }
}
