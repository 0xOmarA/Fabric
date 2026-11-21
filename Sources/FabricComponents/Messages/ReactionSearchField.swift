package import AppKit

/// A reaction search field takes the first click and hands a native confirmation to the picker.
package final class ReactionSearchField: AccessibleTextFieldView {
    /// The owning picker schedules selection after answering the accessibility request.
    package var onConfirm: (@MainActor () -> Void)?

    /// Fits an accessible native editor inside the separately drawn C50 search capsule.
    package func style(placeholder: String, font: NSFont, ink: NSColor, placeholderInk: NSColor) {
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        self.font = font
        textColor = ink
        placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.font: font, .foregroundColor: placeholderInk])
    }

    /// A confirmation is available when there is a picker action or a native field action.
    package override var confirms: Bool {
        onConfirm != nil || super.confirms
    }

    /// The first click from another app reaches the editor.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Routes VoiceOver and Voice Control down the same selection path as Return.
    package override func accessibilityPerformConfirm() -> Bool {
        guard let onConfirm else { return super.accessibilityPerformConfirm() }
        onConfirm()
        return true
    }

    /// Dispatches the legacy field-editor confirmation AppKit sends to a client.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    package nonisolated override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let confirmed = action == .confirm && MainActor.assumeIsolated { onConfirm != nil && accessibilityPerformConfirm() }
        if !confirmed { super.accessibilityPerformAction(action) }
    }

    /// Offers the custom selector only while its owning picker supplies a choice.
    package override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector == #selector(accessibilityPerformConfirm)
            ? onConfirm != nil || super.isAccessibilitySelectorAllowed(selector)
            : super.isAccessibilitySelectorAllowed(selector)
    }
}
