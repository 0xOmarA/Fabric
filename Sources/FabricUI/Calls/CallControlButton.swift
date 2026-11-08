package import AppKit

/// The button of one call control: what takes the click, the keyboard focus and VoiceOver (DESIGN.md 3.25.4's [Call
/// control], 3.25.3's Decline and Accept, the ended window's Close and Call Back).
///
/// Every button is labelled for screen readers and carries the control's identifier, so the accessibility audit and
/// the gui suite find it by role and name. `apply` changes the label, the tooltip, the help text of a disabled control
/// and whether a press works without rebuilding the button, which keeps keyboard focus on a mute button while its state
/// changes. The button draws nothing of its own over glass: the circle (`CallControlCircle`) or the capsule
/// (`CallGlassButton`) around it draws the glyph, the words and the glass.
package class CallControlButton: NSButton {
    /// The control the button stands for.
    package let control: CallControl
    /// What happens when the button is pressed.
    private let onPress: (CallControl) -> Void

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
        setAccessibilityRole(.button)
        apply(state)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`: its label (the button's name for screen readers and its tooltip), the reason it is disabled,
    /// and whether a press does anything.
    func apply(_ state: CallControlState) {
        let label = state.label
        setAccessibilityLabel(label)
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
