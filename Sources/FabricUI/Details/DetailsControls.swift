package import AppKit
internal import FabricComponents

/// The details checkbox's existing entry point for AppKit target/action and row layout.
package final class DetailsCheckbox: FabricChoiceMark {
    /// The measured square's side.
    package static let side: CGFloat = ChoiceMarkVariant.details.side
    /// The space from the heading label's frame to the start of its text.
    static let headingTextInset: CGFloat = 2
    /// The distance from the square's leading edge to the sentence label's frame.
    static let sentenceIndent: CGFloat = 25

    /// The current checkbox value read by the room action's sender.
    package var isOn: Bool {
        get { isChecked }
        set { isChecked = newValue }
    }

    /// A checkbox, on or off, read by VoiceOver as the label.
    package init(isOn: Bool, label: String) {
        super.init(variant: .details, isOn: isOn, label: label)
    }

    /// Checkboxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Slack's select box, as its channel details draw "Everyone ⌄" (`channel-header/043`): a 36 pt outlined box, radius 4,
/// a 1 pt `controlEdge` on `cardBackground`, the choice in 15 pt `bodyText` 13 pt in, and a 10 pt `chevron.down` 16 pt
/// from its trailing edge. A click or Space opens its menu under it.
package final class DetailsSelectBox: NSButton {
    /// The box's height.
    package static let height: CGFloat = 36
    /// The widest the box grows.
    package static let maximumWidth: CGFloat = 224

    /// The menu the box opens.
    package var choices: NSMenu
    /// The words shown.
    package var choice: String {
        didSet { needsLayout = true }
    }
    /// The words' view.
    private let words = detailsLabel("", font: DetailsType.row)
    /// The chevron.
    private let chevron = NSImageView()
    /// The outline.
    private let edge = InsideEdgeLayer()
    /// The pointing hand where a click on the box acts.
    package let pointerHand = PointerHand()
    /// Whether the box shows pressed: while its menu is open, as a pop-up button does.
    package private(set) var isPressed = false {
        didSet {
            if isPressed != oldValue {
                applyFill()
            }
        }
    }
    /// Shows the menu under the box and returns once it closed: `NSMenu.popUp`; a test records the call instead, as no
    /// test runs a menu's tracking loop.
    package var present: @MainActor (NSMenu, CGPoint, NSView) -> Void = { menu, point, view in
        menu.popUp(positioning: nil, at: point, in: view)
    }

    /// A box showing `choice` that opens `choices`, read by VoiceOver as `label`.
    package init(choice: String, choices: NSMenu, label: String) {
        self.choice = choice
        self.choices = choices
        super.init(frame: CGRect(x: 0, y: 0, width: Self.maximumWidth, height: Self.height))
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.addSublayer(edge)
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10, .semibold))
        addSubview(words)
        addSubview(chevron)
        target = self
        action = #selector(open(_:))
        setVoiceOverRole(.popUpButton)
        setVoiceOverLabel(label)
        pointerHand.install(on: self)
    }

    /// Boxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The width the box takes for its words: at most 224 pt.
    package var fittingWidth: CGFloat {
        words.stringValue = choice
        words.sizeToFit()
        return min(Self.maximumWidth, (13 + words.frame.width + 12 + 10 + 16).rounded(.up))
    }

    /// The words, the chevron and the outline.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        words.stringValue = choice
        words.sizeToFit()
        let chevronX = bounds.width - 16 - 10
        chevron.frame = CGRect(x: chevronX, y: (bounds.height - 10) / 2, width: 10, height: 10)
        words.frame = CGRect(
            x: 13, y: ((bounds.height - words.frame.height) / 2).rounded(), width: max(min(words.frame.width, chevronX - 12 - 13), 0), height: words.frame.height)
        words.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        chevron.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.place(in: bounds, radius: InteractionGeometry.detailsSelect.radius, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
        fillLayer()
    }

    /// The fill: `cardBackground`, and C67's pressed fill while the menu is open.
    private func fillLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let state = ContentButtonState(ButtonFaceState(interaction: InteractionState(isEnabled: isEnabled, isPressed: isPressed)))
        let fill = ContentButtonLook.fill(of: .outlined, in: state, appearance: DesignAppearance(effectiveAppearance))
        InteractionTreatmentLayer.placeFace(on: layer, geometry: .detailsSelect, fill: fill)
        CATransaction.commit()
    }

    /// The pressed look came or went: only the fill changes.
    private func applyFill() {
        HoverWork.lookChanges += 1
        fillLayer()
    }

    /// The focus ring follows the rounded box: its words and chevron are subviews, so AppKit has no shape of its own for
    /// it.
    override package func drawFocusRingMask() {
        let radius = InteractionGeometry.detailsSelect.radius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Opens the menu under the box, the box pressed while it is open.
    @objc private func open(_ sender: Any?) {
        isPressed = true
        present(choices, CGPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), self)
        isPressed = false
    }

    /// The words shown, for VoiceOver.
    override package func accessibilityValue() -> Any? {
        choice
    }
}
