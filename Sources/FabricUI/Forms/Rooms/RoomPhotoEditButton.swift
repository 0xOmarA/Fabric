package import AppKit
package import FabricComponents

/// The shared native content button with the app's colour, first-click and pointer policies.
package class FormButton: ContentButtonView, PointerHoverable {
    /// The style from the app's button tokens.
    package let style: ContentButtonStyle
    /// The title's font.
    package let titleFont: NSFont
    /// The title's or symbol's role.
    package let ink: ColourRole
    /// The pointer can reach the button.
    package var isHovered: Bool { isHovering }
    /// The native button is tracking a press.
    package var isPressed: Bool { isTrackingPress }
    /// Whether the button takes part in the row's hover treatment.
    package var litByRow = false {
        didSet {
            if litByRow != oldValue {
                setColours(Self.palette(style: style, ink: ink, litByRow: litByRow))
            }
        }
    }
    /// Whether the action changes shared state and refuses a first click in an inactive window.
    package var refusesFirstClick = false
    /// The hover checks whether a click would reach the button.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where the button can be reached.
    package let pointerHand = PointerHand()
    /// Whether the default button follows the sheet's keyboard focus.
    package var ringFollowsFocus = false {
        didSet {
            guard ringFollowsFocus != oldValue else { return }
            focusRingType = ringFollowsFocus ? .none : .default
            followFocus()
        }
    }
    /// The window's first responder when the ring follows focus.
    private var focusObservation: NSKeyValueObservation?

    /// The visible focus ring, used by keyboard navigation and offscreen samples.
    package var drawsFocusRing: Bool {
        get { showsExteriorFocus }
        set { showsExteriorFocus = newValue }
    }
    /// The ring's measured reach outside the button.
    package static let focusRingOutset = ContentButtonView.focusOutset
    /// The button face without the exterior focus ring.
    package var surface: CGRect { faceBounds }

    /// A native text button with the placement's font and style.
    package init(title: String, style: ContentButtonStyle, font: NSFont? = nil) {
        self.style = style
        ink = style.ink
        titleFont = font ?? style.font
        let edge = InsideEdgeLayer()
        super.init(
            .title(title, titleFont), metrics: Self.metrics(style), edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            colours: Self.palette(style: style, ink: style.ink, litByRow: false)
        )
        configurePointer()
    }

    /// A symbol-only button with the accessible name and matching tooltip.
    package init(symbol: SymbolUse, label: String, ink: ColourRole = ContentButtonStyle.plain.ink) {
        style = .plain
        self.ink = ink
        titleFont = ContentButtonStyle.plain.font
        super.init(
            .icon(FabricSymbol.image(symbol), label), metrics: Self.metrics(.plain),
            colours: Self.palette(style: .plain, ink: ink, litByRow: false)
        )
        configurePointer()
    }

    /// Buttons are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Conveys the app's C67 measurements to the shared button.
    private static func metrics(_ style: ContentButtonStyle) -> ContentButtonMetrics {
        ContentButtonMetrics(
            height: style.height, radius: style.radius, padding: style.padding, outlineWidth: style.edgeWidth,
            fixedWidth: style == .plain ? style.height : nil
        )
    }

    /// Uses the current row and availability to resolve the visible style.
    private static func drawnStyle(_ style: ContentButtonStyle, rowLit: Bool, enabled: Bool) -> ContentButtonStyle {
        rowLit && enabled && style.hasEdge ? .green : style
    }

    /// Resolves the current appearance's roles for the shared title, plate, edge and focus ring.
    private static func palette(
        style: ContentButtonStyle, ink: ColourRole, litByRow: Bool
    ) -> @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours {
        { native, state, enabled in
            let appearance = DesignAppearance(native)
            let drawn = drawnStyle(style, rowLit: litByRow, enabled: enabled)
            let disabledPrimary = !enabled && style == .green
            let look = ContentButtonState(state)
            let fill = disabledPrimary
                ? FabricColor.resolved(.primaryDisabledFill, in: appearance).color
                : ContentButtonLook.fill(of: drawn, in: enabled ? look : .rest, appearance: appearance)
            let title = disabledPrimary ? .primaryDisabledText : drawn == style ? ink : drawn.ink
            return ContentButtonColours(
                fill: fill, ink: FabricColor.resolved(title, in: appearance).color,
                edge: drawn.hasEdge ? FabricColor.resolved(.controlEdge, in: appearance).color : nil,
                focus: FabricColor.resolved(.link, in: appearance).color, opacity: enabled || disabledPrimary ? 1 : 0.45
            )
        }
    }

    /// Hooks the shared button to the window's reach and cursor tracking.
    private func configurePointer() {
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Projects reachable hover into the shared button's face.
    package func pointerHoverChanged(_ hovered: Bool) { setHovered(hovered) }

    /// Rebinds focus observation when the button moves windows.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followFocus()
    }

    /// Follows the sheet's first responder while this is its default action.
    private func followFocus() {
        focusObservation = nil
        guard ringFollowsFocus else { return }
        if let window = FormKit.window(of: self) {
            focusObservation = window.observe(\.firstResponder, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateFocusRing() }
            }
        }
        updateFocusRing()
    }

    /// A different control or field editor takes the default action's ring away.
    private func updateFocusRing() {
        guard ringFollowsFocus else { return }
        let responder = FormKit.window(of: self)?.firstResponder as? NSView
        drawsFocusRing = responder == nil || responder === self
    }

    /// The style visible when a row's highlight is active.
    package var drawnStyle: ContentButtonStyle {
        Self.drawnStyle(style, rowLit: litByRow, enabled: isEnabled)
    }

    /// The visible state of the native button.
    package var lookState: ContentButtonState { ContentButtonState(faceState) }

    /// The role on the button's face, for component samples and caller diagnostics.
    package var fill: ColourRole? {
        let drawn = drawnStyle
        if !isEnabled && style == .green { return .primaryDisabledFill }
        return lookState != .rest && (drawn.hasEdge || drawn == .plain) ? .rowHover : drawn.fill
    }

    /// The resolved face colour, including hover, press and disabled treatments.
    package func fillColour(in appearance: DesignAppearance) -> NSColor? {
        if !isEnabled && style == .green {
            return FabricColor.resolved(.primaryDisabledFill, in: appearance).color
        }
        return ContentButtonLook.fill(of: drawnStyle, in: isEnabled ? lookState : .rest, appearance: appearance)
    }
}

/// Name and Photo's Edit under the room's picture (3.18.2): its click opens the photo's menu, and the menu's Choose
/// Photo… is also the button's VoiceOver action. The class answers its actions itself, as the profile photo does: an
/// assistive application out of process lists only the actions a view's getter returns, and before this the button
/// offered only its press, which pops up a menu an outside client cannot read, so VoiceOver could not choose a room's
/// picture (row B11, 2026-11-16).
package final class RoomPhotoEditButton: FormButton {
    /// What Choose Photo… does; no action is offered while it is nil.
    package var choosePhoto: (@MainActor () -> Void)?

    /// The button's cell answers for it: an outside Accessibility client (VoiceOver, an automation) reaches a button's
    /// cell, not the button, so the actions have to be the cell's (`RoomPhotoEditCell`).
    override package class var cellClass: AnyClass? {
        get { RoomPhotoEditCell.self }
        set {}
    }

    /// The small outlined Edit of the sheet, 22 pt high.
    package static func make() -> RoomPhotoEditButton {
        let button = RoomPhotoEditButton(title: FormsCopy.edit, style: .smallOutlined)
        (button.cell as? RoomPhotoEditCell)?.button = button
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: ContentButtonMetrics.roomPhotoEditHeight),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: button.intrinsicContentSize.width),
        ])
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// Choose Photo…, named as the menu names it: what the cell gives an outside client, and the button to one in
    /// process.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard choosePhoto != nil else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: FormsCopy.choosePhoto) { [weak self] in
                guard let choose = self?.choosePhoto else {
                    return false
                }
                choose()
                return true
            }
        ]
    }
}

/// The cell of the room photo's Edit: the element an outside Accessibility client reaches for the button, so it answers
/// the button's custom actions through the getter, the way `ProfilePhotoButton` answers its own. It holds its button
/// weakly (`RoomPhotoEditButton.make()` sets it): the cell's own `controlView` is an unsafe reference.
package final class RoomPhotoEditCell: NSButtonCell {
    /// The button whose actions the cell answers.
    weak var button: RoomPhotoEditButton?

    /// The button's actions.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        button?.accessibilityCustomActions()
    }
}

/// A row's button and what it does.
final class DirectoryRowButton: FormButton {
    /// What the button does.
    enum Kind {
        /// Join.
        case join
        /// Ask to Join.
        case askToJoin
        /// View.
        case view
        /// Cancel Request.
        case cancelRequest
        /// Create Account….
        case createAccount
    }

    /// What it does.
    var kind = Kind.view
    /// The row's room.
    var room: PublicRoomSummary?

    /// Return and Enter on the focused button press it, as Space does: the person moved keyboard focus to this button,
    /// so it is their choice (3.16.6); the page has no default button, so Return never joins on its own.
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, [.carriageReturn, .enter].contains(event.specialKey) {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }
}
