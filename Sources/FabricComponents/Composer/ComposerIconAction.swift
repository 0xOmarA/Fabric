public import AppKit

/// The composer's native icon action handles selection, press, hover, focus and the format indicator.
open class ComposerIconAction: ActionButtonView {
    /// A selected format stays visibly selected when the button is disabled.
    package var isOn = false {
        didSet { needsDisplay = true }
    }
    /// Underlines Format while its toolbar is open.
    package var isUnderlined = false {
        didSet {
            indicator.isHidden = !isUnderlined
            needsLayout = true
        }
    }
    /// The circle for Add and the rounded rectangle for other tools.
    package var pressRadius = ComposerToolbarMetrics.sendRadius {
        didSet { needsDisplay = true }
    }
    /// Lets the host reveal a contextual action while this button holds keyboard focus.
    package var focusChanged: (Bool) -> Void = { _ in }
    /// Colours for normal, hovered, pressed and selected plates.
    package var plateColour: (InteractionPlate) -> NSColor? = { _ in nil }
    /// The indicator uses the symbol's current colour.
    private let indicator = NSView()
    /// Whether the host's hit test reaches the button.
    private var isHovered = false
    /// The work indicator that can replace the icon without moving the action.
    private var activity: ProgressArcView?

    /// A borderless native button with its symbol, spoken name and tooltip.
    package init(image: NSImage?, ink: NSColor, label: String, tooltip: String?) {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        self.image = image
        setButtonType(.momentaryChange)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        toolTip = tooltip ?? label
        wantsLayer = true
        indicator.wantsLayer = true
        indicator.isHidden = true
        addSubview(indicator)
        setInk(ink)
    }

    /// Icon actions are composed in code.
    public required init?(coder: NSCoder) { nil }

    /// The current foreground role supplied by the host's palette.
    package func setInk(_ ink: NSColor) {
        contentTintColor = ink
        needsDisplay = true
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

    /// The pointer reach is supplied by the host, which knows its overlays.
    package func setHovered(_ hovered: Bool) {
        isHovered = hovered
        needsDisplay = true
    }

    /// Selection and press use the same plate. Disabled actions show neither press nor hover.
    override public var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    /// Disabled actions lose their transient visual feedback.
    override public var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    /// A transparent control stays in the key loop but has no mouse target.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0 else { return nil }
        let hit = super.hitTest(point)
        return hit === indicator || (activity != nil && hit === activity) ? self : hit
    }

    /// Updates a contextual button's focus visibility.
    override public func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged(true) }
        return accepted
    }

    /// Updates a contextual button's focus visibility.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focusChanged(false) }
        return resigned
    }

    /// Resolves dynamic icon and indicator colours for the new native appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The layer draws the current background.
    override public var wantsUpdateLayer: Bool { true }

    /// Applies the common interaction precedence, retaining an applied format's plate when disabled.
    override public func updateLayer() {
        let state = InteractionState(isEnabled: isEnabled, isHovered: isHovered, isPressed: isHighlighted, selection: isOn ? .key : .unselected)
        let plate = isOn ? InteractionPlate.selected : state.plate
        effectiveAppearance.performAsCurrentDrawingAppearance {
            InteractionTreatmentLayer.placeFace(on: layer, geometry: InteractionGeometry(radius: pressRadius, continuous: false), fill: plateColour(plate))
            indicator.layer?.backgroundColor = contentTintColor?.cgColor
        }
    }

    /// Aligns the indicator to the symbol and keeps its gap fixed at any tool size.
    override public func layout() {
        super.layout()
        if let activity {
            let side = activity.intrinsicContentSize.width
            activity.frame.origin = CGPoint(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
        }
        let size = image?.size ?? .zero
        let height = ComposerFieldMetrics.edge
        let gap = ComposerToolbarMetrics.indicatorGap
        let bottom = (bounds.height + size.height) / 2
        let y = isFlipped ? bottom + gap : bounds.height - bottom - gap - height
        indicator.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y.rounded(), width: size.width.rounded(), height: height)
    }
}
