package import AppKit

/// One round button of the call window or the ring mirror.
///
/// Every button is labelled for screen readers and carries the control's identifier, so the accessibility audit
/// and the gui suite find it by role and name. `apply` changes the label, the symbol and whether the button
/// works without rebuilding it, which keeps keyboard focus on a mute button while its state changes.
package final class CallControlButton: NSButton {
    /// The control the button stands for.
    package let control: CallControl
    /// What happens when the button is pressed.
    private let onPress: (CallControl) -> Void

    /// A button for `control` that reports presses to `onPress`, showing `state`.
    init(state: CallControlState, onPress: @escaping (CallControl) -> Void) {
        control = state.control
        self.onPress = onPress
        super.init(frame: .zero)
        bezelStyle = .circular
        setButtonType(.momentaryPushIn)
        imagePosition = .imageOnly
        isBordered = true
        target = self
        action = #selector(pressed)
        identifier = NSUserInterfaceItemIdentifier(state.control.rawValue)
        setAccessibilityIdentifier(state.control.rawValue)
        setAccessibilityRole(.button)
        translatesAutoresizingMaskIntoConstraints = false
        apply(state)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`: its label (the button's name for screen readers and its tooltip), its symbol and whether a
    /// press does anything.
    func apply(_ state: CallControlState) {
        let label = state.label
        setAccessibilityLabel(label)
        toolTip = label
        image = NSImage(systemSymbolName: state.control.symbol(reading: state.reading), accessibilityDescription: label)
        switch state.availability {
        case .available: isEnabled = true
        case .unavailable: isEnabled = false
        }
    }

    /// Forwards a press.
    @objc private func pressed() {
        onPress(control)
    }
}
