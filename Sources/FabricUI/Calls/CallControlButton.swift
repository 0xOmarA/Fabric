package import AppKit
package import FabricComponents

/// The button of one call control: what takes the click, the keyboard focus and VoiceOver (DESIGN.md 3.25.4's [Call
/// control], 3.25.3's Decline and Accept, the ended window's Close and Call Back).
///
/// Every button is labelled for screen readers and carries the control's identifier, so the accessibility audit and
/// the gui suite find it by role and name. `apply` changes the label, the tooltip, the help text of a disabled control
/// and whether a press works without rebuilding the button, which keeps keyboard focus on a mute button while its state
/// changes. The button draws nothing of its own over glass: the circle (`CallControlCircle`) or the capsule
/// (`CallGlassButton`) around it draws the glyph, the words and the glass.
package class CallControlButton: CallPressableButton {
    /// The control the button stands for.
    package let control: CallControl
    /// What happens when the button is pressed.
    var onPress: (CallControl) -> Void

    /// A button for `control` that reports presses to `onPress`, showing `state`.
    init(state: CallControlState, onPress: @escaping (CallControl) -> Void) {
        control = state.control
        self.onPress = onPress
        super.init(frame: .zero)
        title = ""
        setButtonType(.momentaryPushIn)
        imagePosition = .noImage
        target = self
        action = #selector(pressed)
        identifier = NSUserInterfaceItemIdentifier(state.control.rawValue)
        setAccessibilityIdentifier(state.control.rawValue)
        setVoiceOverRole(.button)
        apply(state)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`: its label (the button's name for screen readers and its tooltip), the reason it is disabled,
    /// and whether a press does anything.
    func apply(_ state: CallControlState) {
        let label = state.label
        setVoiceOverLabel(label)
        toolTip = state.help ?? label
        setAccessibilityHelp(state.help)
        isEnabled = state.isEnabled
    }

    /// The whole button takes the click, also over the glyph and the words drawn inside it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        isHiddenOrHasHiddenAncestor || !frame.contains(point) ? nil : self
    }

    /// Forwards a press.
    @objc private func pressed() {
        onPress(control)
    }
}

/// A button of the call window that shows the pointing hand while a click on it acts (`PointerHand`, the lead's rule of
/// 2026-11-13) and tells the shape around it when AppKit holds it pressed, which AppKit does through the cell's highlight
/// while it tracks a click with the pointer inside the button, so the shape draws the pressed fill (DESIGN.md 3.25.4).
/// It draws no hover look: Slack's huddle toolbar draws none (`huddles/024`, `huddles/029`).
package class CallPressableButton: ActionButtonView {
    /// The pointing hand over the button while it is enabled.
    package let pointerHand = PointerHand()
    /// Hears each change of the pressed state.
    var onPressedChange: () -> Void = {}

    /// A button with the hand installed.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        pointerHand.install(on: self)
        (cell as? CallPressableCell)?.changed = { [weak self] in
            self?.onPressedChange()
        }
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that reports the highlight.
    override package class var cellClass: AnyClass? {
        get { CallPressableCell.self }
        set {}
    }

    /// Whether AppKit holds the button pressed now.
    package var isPressed: Bool {
        cell?.isHighlighted == true
    }
}

/// The cell of a `CallPressableButton`: tells the button when its highlight changes, whichever way AppKit changed it.
final class CallPressableCell: NSButtonCell {
    /// Hears each change of the highlight.
    var changed: (() -> Void)?
    /// The highlight last told to `changed`, so the setter and the drawing path never tell one change twice.
    private var told = false

    /// The highlight AppKit sets for a keyboard press and some clicks.
    override var isHighlighted: Bool {
        didSet { tell() }
    }

    /// A real press with the pointer: AppKit's tracking draws the highlight here without the setter above (B-9), as
    /// `NativeHeldButtonCell` hears it for the select.
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        super.highlight(flag, withFrame: cellFrame, in: controlView)
        tell()
    }

    /// Tells `changed` when the highlight differs from what it last told.
    private func tell() {
        guard isHighlighted != told else { return }
        told = isHighlighted
        changed?()
    }
}
