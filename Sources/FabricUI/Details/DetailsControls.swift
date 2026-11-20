package import AppKit
import FabricComponents

/// Slack's checkbox, as its channel details draw "Channel member suggestions" (`channel-header/043`): a 14 pt square,
/// radius 3, filled in `checkboxOn` (Slack's own choice blue, sampled at #0275FF) with a `prefsChoiceMark` check while on (white in
/// light, Slack's dark ink on its pale blue in dark), a 1 pt `controlEdge` outline on `cardBackground` while off.
/// A click or Space turns it; its action follows, and VoiceOver reads it as a checkbox.
package final class DetailsCheckbox: NSButton {
    /// The square's side.
    package static let side: CGFloat = 14
    /// The space from the heading label's frame to the start of its text.
    static let headingTextInset: CGFloat = 2
    /// The distance from the square's leading edge to the sentence label's frame.
    static let sentenceIndent: CGFloat = 25
    /// The pointing hand where a click on the box acts.
    package let pointerHand = PointerHand()

    /// Whether it is checked.
    package var isOn: Bool {
        get { state == .on }
        set {
            state = newValue ? .on : .off
            needsDisplay = true
        }
    }

    /// A checkbox, on or off, read by VoiceOver as `label`.
    package init(isOn: Bool, label: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setButtonType(.switch)
        isBordered = false
        title = ""
        imagePosition = .noImage
        state = isOn ? .on : .off
        focusRingType = .exterior
        setVoiceOverRole(.checkBox)
        setVoiceOverLabel(label)
        pointerHand.install(on: self)
    }

    /// The square the box draws in.
    private var box: CGRect {
        CGRect(x: 0, y: (bounds.height - Self.side) / 2, width: Self.side, height: Self.side)
    }

    /// The focus ring follows the rounded square: the box draws itself with no title or image, so AppKit has no shape of
    /// its own for it.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        box
    }

    /// Checkboxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The square and, while on, the check.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let box = self.box
        if isOn {
            FabricColor.resolved(.checkboxOn, in: appearance).color.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            let check = NSBezierPath()
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            let flipped = isFlipped
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.minX + x, y: flipped ? box.minY + y : box.maxY - y)
            }
            check.move(to: point(3.4, 7.2))
            check.line(to: point(6, 9.8))
            check.line(to: point(10.8, 4.4))
            FabricColor.resolved(.prefsChoiceMark, in: appearance).color.setStroke()
            check.stroke()
        } else {
            let outline = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            FabricColor.resolved(.cardBackground, in: appearance).color.setFill()
            outline.fill()
            outline.lineWidth = 1
            FabricColor.resolved(.metaText, in: appearance).color.setStroke()
            outline.stroke()
        }
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Accessibility's value: 1 while checked.
    override package func accessibilityValue() -> Any? {
        isOn ? 1 : 0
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
    /// The measured radius of the channel-details select.
    private static let radius: CGFloat = 4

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
        edge.place(in: bounds, radius: Self.radius, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
        fillLayer()
    }

    /// The fill: `cardBackground`, and C67's pressed fill while the menu is open.
    private func fillLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let state = ContentButtonState(interaction: InteractionState(isEnabled: isEnabled, isPressed: isPressed))
        let fill = ContentButtonLook.fill(of: .outlined, in: state, appearance: DesignAppearance(effectiveAppearance))
        InteractionTreatmentLayer.placeFace(on: layer, geometry: InteractionGeometry(radius: Self.radius, continuous: true), fill: fill)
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
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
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
