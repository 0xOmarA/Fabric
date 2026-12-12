public import AppKit
package import SwiftUI

/// The user's current editing callbacks for a native form field.
package struct TextFieldCallbacks {
    /// Reports typing, input method changes, and accessibility edits from the same AppKit delegate.
    package let changed: (String) -> Void
    /// Reports when the native field editor starts or ends editing.
    package let focusChanged: (Bool) -> Void
    /// The form action that Return and an accessible confirm share.
    package let submit: (() -> Void)?
    /// The form action Escape invokes while editing.
    package let cancel: (() -> Void)?

    /// Installs only the actions the form can perform.
    package init(
        changed: @escaping (String) -> Void, focusChanged: @escaping (Bool) -> Void, submit: (() -> Void)? = nil, cancel: (() -> Void)? = nil
    ) {
        self.changed = changed
        self.focusChanged = focusChanged
        self.submit = submit
        self.cancel = cancel
    }
}

/// Binds a native text or secure field to its form while keeping AppKit's real field editor and accessibility cell.
package final class TextFieldEditor: NSObject, NSTextFieldDelegate {
    /// The binding for the current host identity.
    package var callbacks: TextFieldCallbacks
    /// Search fields clear their active edit before Escape can dismiss the surrounding dialog.
    package var clearsSearchOnEscape = false
    /// Whether the field has the keyboard, as it last said.
    private var hasKeyboard = false

    /// A native editor binding whose callbacks are refreshed when its host updates.
    package init(_ callbacks: TextFieldCallbacks) {
        self.callbacks = callbacks
        super.init()
    }

    /// Supplies the existing editor font and roles while leaving its visible plate to the field chrome.
    package func configureChrome(
        for field: NSTextField, font: NSFont, ink: NSColor, placeholder: (text: String, ink: NSColor)? = nil
    ) {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = ink
        if let placeholder {
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder.text, attributes: [.font: font, .foregroundColor: placeholder.ink])
        }
    }

    /// Names the active field and installs its edit, confirm, and focus routes. Leaving the field sends no submit.
    package func install(on field: NSTextField, label: String, value: String, sendsCommands: Bool) {
        field.delegate = self
        let heard: (Bool) -> Void = { [weak self] taken in self?.keyboard(taken) }
        (field as? AccessibleTextFieldView)?.keyboardChanged = heard
        (field as? AccessibleSecureFieldView)?.keyboardChanged = heard
        show(value, in: field, enabled: field.isEnabled, label: label)
        if sendsCommands {
            field.target = self
            field.action = #selector(confirmed(_:))
            field.cell?.sendsActionOnEndEditing = false
        }
    }

    /// Follows the model's updates without changing the editor text for equal values.
    package func show(_ value: String, in field: NSTextField, enabled: Bool, label: String) {
        if field.stringValue != value {
            field.stringValue = value
        }
        if field.accessibilityLabel() != label || field.cell?.accessibilityLabel() != label {
            field.setAccessibilityLabel(label)
            field.cell?.setAccessibilityLabel(label)
        }
        field.isEnabled = enabled
    }

    /// Measures the same native line fragments the field editor uses, bounded by the placement's line count.
    package static func fittingSize(for field: NSTextField, width: CGFloat?, font: NSFont, lines: ClosedRange<Int>?) -> CGSize {
        let width = width ?? field.intrinsicContentSize.width
        let line = NSLayoutManager().defaultLineHeight(for: font).rounded(.up)
        guard let lines, let cell = field.cell else {
            return CGSize(width: width, height: line)
        }
        let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(width, 1), height: .greatestFiniteMagnitude)).height
        let shown = min(max((needed / line).rounded(.up), CGFloat(lines.lowerBound)), CGFloat(lines.upperBound))
        return CGSize(width: width, height: shown * line)
    }

    /// Publishes the typed or accessible value supplied by the field.
    package func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else {
            return
        }
        callbacks.changed(field.stringValue)
    }

    /// The editor took focus.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        keyboard(true)
    }

    /// The editor released focus, unless the field already holds the keyboard again: AppKit tells the end of editing
    /// after Tab moved the keyboard on, and in a window whose only field this is the keyboard is back (B-95).
    package func controlTextDidEndEditing(_ notification: Notification) {
        if let field = notification.object as? NSTextField, field.currentEditor() != nil {
            return
        }
        keyboard(false)
    }

    /// The field took (true) or gave away the keyboard: the form hears it once per change.
    private func keyboard(_ taken: Bool) {
        guard taken != hasKeyboard else { return }
        hasKeyboard = taken
        callbacks.focusChanged(taken)
    }

    /// A form asked for the keyboard (`requested`, a destination's focus request): the field takes it once it is in a
    /// window, after the current update, unless it has it already. A form never takes the keyboard away this way.
    package func follow(focus requested: Bool, in field: NSTextField) {
        guard requested, !hasKeyboard else { return }
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, !self.hasKeyboard, let window = AppKitFormWindow.containing(field) else { return }
            _ = window.makeFirstResponder(field)
        }
    }

    /// Native accessibility confirm and the field's target/action route share Return's action.
    @objc package func confirmed(_ sender: Any?) {
        callbacks.submit?()
    }

    /// Intercepts only Return and Escape when the form has those commands.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let command: (() -> Void)?
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): command = callbacks.submit
        case #selector(NSResponder.cancelOperation(_:)):
            if clearsSearchOnEscape, !textView.string.isEmpty, !textView.hasMarkedText() {
                // A state-only clear doesn't reach the editor until the next view update.
                // Replace the live query now so a following key starts the next search.
                textView.insertText("", replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
                return true
            }
            command = callbacks.cancel
        default: command = nil
        }
        guard let command else {
            return false
        }
        command()
        return true
    }
}

/// The measured C69 outer sizes of a line field and a growing text area.
nonisolated package enum TextFieldChromeVariant: Sendable, Equatable {
    /// A 36 pt field around one editor line.
    case line
    /// A field whose editor supplies its current multiline height.
    case area
    /// A taller field around one larger editor line, as Slack's Set a status field.
    case large

    /// The line's measured visible height.
    package static let lineHeight: CGFloat = 36
    /// The large line's measured visible height.
    package static let largeHeight: CGFloat = 44
    /// The leading and trailing inner space.
    package static let inset: CGFloat = 12
    /// The area has 13 pt above and below its line fragments.
    package static let areaInset: CGFloat = 13
    /// The C69 face radius.
    package static let radius: CGFloat = 8
}

/// The same visible field plate, inner border and focus halo for normal, secure and wrapping input.
package struct TextFieldChrome: ViewModifier {
    /// The measured editor size.
    let variant: TextFieldChromeVariant
    /// Whether its native editor has focus.
    let focused: Bool
    /// The resting plate role.
    let fill: Color
    /// The resting edge role.
    let outline: Color
    /// The focus border and halo role.
    let focusInk: Color
    /// The measured outside focus halo's width and opacity.
    let haloWidth: CGFloat
    /// The opacity of the focus role in the halo.
    let haloOpacity: CGFloat
    /// Whether the native editor is currently available.
    @Environment(\.isEnabled) private var isEnabled

    /// Wraps one native editor in its theme's measured chrome.
    package init(
        variant: TextFieldChromeVariant, focused: Bool, fill: Color, outline: Color, focus: Color, haloWidth: CGFloat, haloOpacity: CGFloat
    ) {
        self.variant = variant
        self.focused = focused
        self.fill = fill
        self.outline = outline
        focusInk = focus
        self.haloWidth = haloWidth
        self.haloOpacity = haloOpacity
    }

    /// Fits the exact same plate around the line and growing field, with inaccessible decorative chrome.
    package func body(content: Content) -> some View {
        let radius = TextFieldChromeVariant.radius
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let activeFocus = InteractionState(isEnabled: isEnabled, isFocused: focused).drawsFocus
        let area = variant == .area
        content
            .padding(.horizontal, TextFieldChromeVariant.inset)
            .padding(.vertical, area ? TextFieldChromeVariant.areaInset : 0)
            .frame(height: Self.height(of: variant))
            .frame(maxWidth: area ? .infinity : nil, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(activeFocus ? focusInk : outline, lineWidth: 1))
            .background(
                RoundedRectangle(cornerRadius: radius + haloWidth, style: .circular)
                    .fill(focusInk.opacity(activeFocus ? haloOpacity : 0)).padding(-haloWidth))
    }

    /// The fixed height of a one-line variant; nil for the growing area.
    private static func height(of variant: TextFieldChromeVariant) -> CGFloat? {
        switch variant {
        case .line: TextFieldChromeVariant.lineHeight
        case .large: TextFieldChromeVariant.largeHeight
        case .area: nil
        }
    }
}
