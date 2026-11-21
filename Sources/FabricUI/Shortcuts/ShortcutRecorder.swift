package import AppKit
package import FabricComponents
internal import FabricStrings
internal import SwiftUI

/// An AppKit button in the form that records the next combination once activated.
struct ShortcutRecorder: NSViewRepresentable {
    /// The current keys.
    let label: String
    /// Stable identity for the command's accessibility control.
    let commandID: String
    /// The name used to distinguish record controls in VoiceOver.
    let commandName: String
    /// Applies the recorded candidate through Settings validation.
    let record: (MenuKeyEquivalent) -> Void

    /// Creates an accessible native button.
    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton(frame: .zero)
        let identifier = "fabric.shortcut." + commandID
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityElement(true)
        button.setAccessibilityIdentifier(identifier)
        return button
    }

    /// Refreshes the visible label and handler.
    func updateNSView(_ view: ShortcutRecorderButton, context: Context) {
        view.setAssignment(label, commandName: commandName, record: record)
    }
}

/// Captures a key in the Settings window's normal event path.
package final class ShortcutRecorderButton: ActionButtonView {
    /// Whether activation has opened the recording session.
    private var recording = false
    /// The label to restore after recording.
    private var assignment = ""
    /// The Settings action that receives one candidate.
    private var record: (MenuKeyEquivalent) -> Void = { _ in }

    /// Installs the native activation action.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        reach = .local
        bezelStyle = .rounded
        setButtonType(.momentaryChange)
        setAccessibilityRole(.button)
        cell?.setAccessibilityRole(.button)
        target = self
        action = #selector(beginRecording)
    }

    /// Builds views in code only.
    package required init?(coder: NSCoder) { nil }

    /// Recording can take focus even with system keyboard navigation turned off.
    override package var acceptsFirstResponder: Bool { true }

    /// Shows the live binding unless the button is waiting for a key.
    func setAssignment(_ title: String, commandName: String, record: @escaping (MenuKeyEquivalent) -> Void) {
        assignment = title
        self.record = record
        let spoken = commandName + " " + title
        setAccessibilityLabel(spoken)
        cell?.setAccessibilityLabel(spoken)
        if !recording { self.title = title }
    }

    /// Starts recording with this button as the first responder.
    @objc private func beginRecording() {
        guard let host = NSApp.windows.first(where: { window in
            window.contentView.map { isDescendant(of: $0) } ?? false
        }), host.makeFirstResponder(self) else { return }
        recording = true
        title = L10n.shortcutsRecord()
    }

    /// Records a key before AppKit performs an existing menu action.
    package func recordIfActive(_ event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return false }
        recording = false
        title = assignment
        let modifiers = MenuModifiers(event.modifierFlags)
        guard let raw = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
              !raw.isEmpty, raw != "\u{1b}" || !modifiers.isEmpty else { return true }
        record(MenuKeyEquivalent(raw.lowercased(), modifiers))
        return true
    }

    /// Records an unmodified key through the button's ordinary key event.
    override package func keyDown(with event: NSEvent) {
        if !recordIfActive(event) { super.keyDown(with: event) }
    }

    /// Cancels recording when focus leaves the control.
    override package func resignFirstResponder() -> Bool {
        recording = false
        title = assignment
        return super.resignFirstResponder()
    }
}
