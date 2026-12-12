public import AppKit

/// The size and corners of one icon button placement, from Slack's `c-icon_button` (spec/components.md): 28 pt with
/// 4 pt corners in the message box, 28 pt with 8 pt corners in headers and panes, 32 pt with 8 pt corners on a
/// message's actions, 36 pt with 8 pt corners for a dialog's close, and a circle. The plate fills the button's bounds.
nonisolated package struct IconButtonShape: Sendable, Equatable {
    /// The button's side.
    package var side: CGFloat
    /// The plate's corner radius; a circle has half its side.
    package var radius: CGFloat
    /// Whether the plate is a circle of whatever side the host gives the button.
    package var isCircle: Bool

    /// A square button of `side` with `radius` corners.
    package init(side: CGFloat, radius: CGFloat) {
        self.side = side
        self.radius = radius
        isCircle = false
    }

    /// A round button of `side`.
    package static func circle(side: CGFloat) -> Self {
        var shape = Self(side: side, radius: side / 2)
        shape.isCircle = true
        return shape
    }

    /// The message box's tools and fill rows (`p-composer__button`, `c-wysiwyg_container__button`).
    package static let composer = Self(side: 28, radius: 4)
    /// Header, pane and card controls (`c-icon_button--size_medium`, `p-flexpane_header__control`).
    package static let header = Self(side: 28, radius: 8)
    /// The actions over a hovered message (`c-message_actions__button`).
    package static let messageAction = Self(side: 32, radius: 8)
    /// A dialog's close (`c-dialog__close`, `c-sk-modal__close_button`).
    package static let dialogClose = Self(side: 36, radius: 8)
    /// A sidebar section heading's + and More actions (`p-channel_sidebar__section_heading`'s section buttons).
    package static let sectionHeading = Self(side: 20, radius: 4)
    /// The round button (`c-icon_button--circle`, 28.8 pt in Slack).
    package static let circle = circle(side: 28)

    /// The plate's radius in `bounds`.
    package func radius(in bounds: CGRect) -> CGFloat {
        let half = min(bounds.width, bounds.height) / 2
        return isCircle ? half : min(radius, half)
    }
}

/// Slack's icon button motion and glyph sizes.
nonisolated package enum IconButtonMetrics {
    /// The colour transition of `c-icon_button`: `color, background-color` over 80 ms.
    package static let colourDuration: CFTimeInterval = 0.08
    /// Its curve, `cubic-bezier(0.36, 0.19, 0.29, 1)`.
    package static let colourCurve: (Float, Float, Float, Float) = (0.36, 0.19, 0.29, 1)
    /// The glyph of a 28 pt button (`--size_smedium`).
    package static let glyph: CGFloat = 18
    /// The glyph of a dialog close and a `--size_medium` button.
    package static let largeGlyph: CGFloat = 20
    /// Slack's opacity for an unavailable icon button.
    package static let disabledAlpha: CGFloat = 0.3
}

/// The colours of an icon button, resolved in the button's appearance: dynamic colours from the host's palette.
package struct IconButtonColours {
    /// The glyph at rest.
    package var ink: NSColor
    /// The glyph while hovered; nil keeps `ink`.
    package var hoverInk: NSColor?
    /// The plate while the pointer reaches the button; nil draws none.
    package var hover: NSColor?
    /// The plate while pressed; nil uses `hover`.
    package var pressed: NSColor?
    /// The plate while the button is on (an applied format, an emoji already given); nil uses `pressed`.
    package var selected: NSColor?
    /// The glyph while the button is on; nil keeps the resting or hovered ink.
    package var selectedInk: NSColor?
    /// The glyph while pressed; nil keeps the resting or hovered ink.
    package var pressedInk: NSColor?

    /// A palette with the given roles.
    package init(
        ink: NSColor, hoverInk: NSColor? = nil, hover: NSColor? = nil, pressed: NSColor? = nil, selected: NSColor? = nil,
        selectedInk: NSColor? = nil, pressedInk: NSColor? = nil
    ) {
        self.ink = ink
        self.hoverInk = hoverInk
        self.hover = hover
        self.pressed = pressed
        self.selected = selected
        self.selectedInk = selectedInk
        self.pressedInk = pressedInk
    }

    /// The plate for one interaction state.
    package func plate(_ plate: InteractionPlate) -> NSColor? {
        switch plate {
        case .rest, .disabled: nil
        case .hovered: hover
        case .pressed: pressed ?? hover
        case .selected, .selectedInactive: selected ?? pressed ?? hover
        }
    }
}

/// The one icon button (Slack's `c-icon_button`): a borderless native button showing a glyph (or an emoji title) on a
/// plate that fills its bounds at its shape's corners, with the rest, hover, press and on states, the keyboard focus
/// ring on the plate's outline, an optional underline (Format while its toolbar is open) and an optional work indicator
/// in place of the glyph.
///
/// The host decides the hover, by the rule that a button is hovered only where a click would reach it: the app's
/// adapter feeds it from a `PointerHover`, and a host that tracks the pointer itself (the hover bar, the files grid)
/// calls `setHovered(_:animated:)`. Hover changes fade over Slack's 80 ms; every other change applies in one frame.
///
/// ```swift
/// let star = IconButtonView(image: glyph, label: "Star", shape: .header, colours: IconButtonColours(ink: ink, hover: wash))
/// star.setHovered(true)
/// ```
open class IconButtonView: ActionButtonView {
    /// The size and corners.
    package var shape: IconButtonShape {
        didSet {
            noteFocusRingMaskChanged()
            placePlate()
        }
    }
    /// The glyph and plate colours.
    package var colours: IconButtonColours {
        didSet { refreshLook() }
    }
    /// A selected format stays visibly selected when the button is disabled.
    package var isOn = false {
        didSet {
            if isOn != oldValue { refreshLook() }
        }
    }
    /// Underlines the glyph: Format while its toolbar is open.
    package var isUnderlined = false {
        didSet {
            indicator.isHidden = !isUnderlined
            needsLayout = true
        }
    }
    /// The button's opacity while it is unavailable; nil leaves the dimming to the glyph's colour.
    package var disabledAlpha: CGFloat? {
        didSet { applyAlpha() }
    }
    /// Whether a hover fades in and out over Slack's 80 ms; a section heading's buttons change at once, as Slack's do.
    package var fadesHover = true
    /// Lets the host reveal a contextual action while this button holds keyboard focus.
    package var focusChanged: (Bool) -> Void = { _ in }
    /// The host's pointer and keyboard policy, kept as long as the button.
    package var hostInstallation: AnyObject?
    /// Whether the host's hit test reaches the button.
    package private(set) var isHovered = false
    /// The underline uses the glyph's current colour.
    private let indicator = NSView()
    /// Activity enlarges the glyph on hover without moving the plate or the click target.
    private var hoverGlyph: CALayer?
    /// The work indicator that can replace the icon without moving the action.
    private var activity: ProgressArcView?

    /// A borderless native button with its glyph, spoken name, tooltip, shape and colours.
    package init(image: NSImage?, label: String, tooltip: String? = nil, shape: IconButtonShape = .header, colours: IconButtonColours) {
        self.shape = shape
        self.colours = colours
        super.init(frame: CGRect(x: 0, y: 0, width: shape.side, height: shape.side))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        self.image = image
        setButtonType(.momentaryChange)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        let tip = tooltip ?? label
        toolTip = tip.isEmpty ? nil : tip
        wantsLayer = true
        indicator.wantsLayer = true
        indicator.isHidden = true
        addSubview(indicator)
        refreshLook()
    }

    /// Icon buttons are composed in code.
    public required init?(coder: NSCoder) { nil }

    /// An outside Accessibility client reaches the button's cell, not the button, so the cell answers VoiceOver's press.
    override open class var cellClass: AnyClass? {
        get { IconButtonCell.self }
        set {}
    }

    /// What VoiceOver's press does where the host decides it, returning whether it acted; nil presses as a click does.
    package var accessibilityPress: (() -> Bool)? {
        get { (cell as? IconButtonCell)?.press }
        set { (cell as? IconButtonCell)?.press = newValue }
    }

    /// The glyph's current colour: on, hovered or at rest.
    package var currentInk: NSColor {
        if isOn, let selected = colours.selectedInk {
            return selected
        }
        if isHighlighted && isEnabled, let pressed = colours.pressedInk {
            return pressed
        }
        if isHovered && isEnabled, let hover = colours.hoverInk {
            return hover
        }
        return colours.ink
    }

    /// Replaces the icon with the shared work indicator while preserving the native action and hit target.
    package func showActivity(_ message: String?, animates: Bool = false) {
        if let message {
            if let activity {
                activity.animates = animates
            } else {
                let arc = ProgressArcView(animates: animates) { [weak self] _ in self?.contentTintColor ?? .labelColor }
                activity = arc
                addSubview(arc)
                imagePosition = .noImage
                setAccessibilityValue(message)
                cell?.setAccessibilityValue(message)
                needsLayout = true
            }
        } else if let activity {
            activity.animates = false
            activity.removeFromSuperview()
            self.activity = nil
            imagePosition = .imageOnly
            setAccessibilityValue(nil)
            cell?.setAccessibilityValue(nil)
        }
    }

    /// For buttons whose artwork grows on hover. Keep the mask sharp at the largest Retina size.
    func installHoverGlyph(_ symbol: SlackComposerGlyph) {
        let side = IconButtonMetrics.glyph
        let glyph = CALayer()
        glyph.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let mask = CALayer()
        mask.frame = glyph.bounds
        mask.contents = symbol.image(side: side * 3)
        glyph.mask = mask
        hoverGlyph?.removeFromSuperlayer()
        hoverGlyph = glyph
        layer?.addSublayer(glyph)
        placePlate()
    }

    private func zoom(_ glyph: CALayer, hovered: Bool, animated: Bool) {
        let key = "transform.scale"
        let scale: CGFloat = hovered ? 1.2 : 1
        let from = (glyph.presentation() ?? glyph).affineTransform().a
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.removeAnimation(forKey: key)
        glyph.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let zoom = CABasicAnimation(keyPath: key)
            zoom.fromValue = from
            zoom.toValue = scale
            zoom.duration = IconButtonMetrics.colourDuration
            let curve = IconButtonMetrics.colourCurve
            zoom.timingFunction = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
            glyph.add(zoom, forKey: key)
        }
        CATransaction.commit()
    }

    /// Shows or drops the hover. The plate and glyph fade over Slack's 80 ms when `animated`; a host reusing the button
    /// for other content, or a covering view, drops it at once.
    package func setHovered(_ hovered: Bool, animated: Bool = true) {
        if let hoverGlyph, hovered != isHovered || !animated {
            zoom(hoverGlyph, hovered: hovered, animated: animated)
        }
        guard hovered != isHovered else {
            if !animated { layer?.removeAnimation(forKey: ReachableHover.contentsAnimationKey) }
            return
        }
        isHovered = hovered
        if animated, fadesHover, let layer, colours.plate(.hovered) != nil || colours.hoverInk != nil {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = IconButtonMetrics.colourDuration
            let curve = IconButtonMetrics.colourCurve
            fade.timingFunction = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
            ReachableHover.holdFirstFrame(fade)
            layer.add(fade, forKey: ReachableHover.contentsAnimationKey)
        } else {
            layer?.removeAnimation(forKey: ReachableHover.contentsAnimationKey)
        }
        refreshLook()
    }

    /// The pointer came onto or left the button where a click reaches it (the app's `PointerHover` calls this).
    open func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// Selection and press use the same plate. Disabled actions show neither press nor hover.
    override public var isHighlighted: Bool {
        didSet { refreshLook() }
    }

    /// A press shows its plate and glyph as AppKit's tracking highlights the button.
    override public func highlight(_ flag: Bool) {
        super.highlight(flag)
        refreshLook()
    }

    /// Disabled actions lose their transient visual feedback.
    override public var isEnabled: Bool {
        didSet {
            applyAlpha()
            refreshLook()
        }
    }

    /// A transparent control stays in the key loop but has no mouse target.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0 else { return nil }
        let hit = super.hitTest(point)
        return hit === indicator || (activity != nil && hit === activity) ? self : hit
    }

    /// Tells the host that the button took keyboard focus.
    override public func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged(true) }
        return accepted
    }

    /// Tells the host that the button lost keyboard focus.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focusChanged(false) }
        return resigned
    }

    /// The focus ring follows the plate.
    override public var focusRingMaskBounds: NSRect { bounds }

    /// Fills the ring's mask: the plate's outline.
    override public func drawFocusRingMask() {
        let radius = shape.radius(in: bounds)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// Resolves dynamic glyph and plate colours for the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// A hidden button has no pointer over it: shown again (a reused row, a bar for another item), it starts at rest.
    override public func viewDidHide() {
        super.viewDidHide()
        setHovered(false, animated: false)
    }

    /// The layer draws the current plate.
    override public var wantsUpdateLayer: Bool { true }

    /// Places the current plate, for a new appearance or size.
    override public func updateLayer() {
        placePlate()
    }

    /// A circle's corners follow its side: a new size places the plate again at once.
    override public func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { placePlate() }
    }

    /// Aligns the underline to the glyph and keeps its gap fixed at any size.
    override public func layout() {
        super.layout()
        if let activity {
            let side = activity.intrinsicContentSize.width
            activity.frame.origin = CGPoint(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
        }
        let size = image?.size ?? .zero
        let height = ComposerToolbarMetrics.indicatorSize.height
        let gap = ComposerToolbarMetrics.indicatorGap
        let bottom = (bounds.height + size.height) / 2
        let y = isFlipped ? bottom + gap : bounds.height - bottom - gap - height
        let width = ComposerToolbarMetrics.indicatorSize.width
        indicator.frame = CGRect(x: (bounds.width - width).rounded() / 2, y: (y * 2).rounded() / 2, width: width, height: height)
    }

    /// The glyph's colour and the plate for the current state.
    private func refreshLook() {
        let ink = currentInk
        if contentTintColor != ink {
            contentTintColor = ink
        }
        placePlate()
    }

    /// Places the plate for the current state at once, so no frame shows the previous one: the common interaction
    /// precedence, keeping an applied format's plate when disabled.
    private func placePlate() {
        guard let layer else {
            return
        }
        let state = InteractionState(isEnabled: isEnabled, isHovered: isHovered, isPressed: isHighlighted, selection: isOn ? .key : .unselected)
        let plate = isOn ? InteractionPlate.selected : state.plate
        effectiveAppearance.performAsCurrentDrawingAppearance {
            InteractionTreatmentLayer.placeFace(
                on: layer, geometry: InteractionGeometry(radius: shape.radius(in: bounds), continuous: false), fill: colours.plate(plate))
            indicator.layer?.backgroundColor = currentInk.cgColor
            if let hoverGlyph {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                hoverGlyph.backgroundColor = currentInk.cgColor
                hoverGlyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
                CATransaction.commit()
            }
        }
    }

    /// Dims the whole button while it is unavailable, where the host asks for it.
    private func applyAlpha() {
        guard let disabledAlpha else {
            return
        }
        alphaValue = isEnabled ? 1 : disabledAlpha
    }
}

/// The icon button's cell, the element VoiceOver presses: the host's answer where it gives one, else a click.
final class IconButtonCell: NSButtonCell {
    /// The host's press, returning whether it acted.
    var press: (() -> Bool)?

    /// Presses as the host decides, or as a click.
    override func accessibilityPerformPress() -> Bool {
        press?() ?? super.accessibilityPerformPress()
    }
}
