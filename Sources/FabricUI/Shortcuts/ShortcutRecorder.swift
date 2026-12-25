package import AppKit
package import FabricComponents
internal import FabricStrings
internal import SwiftUI

/// Embeds the native button that records the next key after activation.
struct ShortcutRecorder: View {
    /// The current keys.
    let label: String
    /// Stable identity for the command's accessibility control.
    let commandID: String
    /// The command name exposed with the current assignment.
    let commandName: String
    /// Applies the recorded candidate through Settings validation.
    let record: (MenuKeyEquivalent) -> Void
    var recordClick: ((MenuModifiers) -> Void)?
    var dismissPrompt: (() -> Void)?
    /// The enabled Clear and Reset controls beside the recorder.
    let rowActions: [ShortcutEditorRowAction: () -> Void]
    @Environment(\.fabricContrast) private var contrast
    @State private var hovered = false

    /// Keeps the native recorder in place when Settings updates its assignment.
    var body: some View {
        NativeFormControl<ShortcutRecorderButton>(make: {
            let button = ShortcutRecorderButton(frame: .zero)
            let identifier = "fabric.shortcut." + commandID
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.setAccessibilityElement(true)
            button.setAccessibilityIdentifier(identifier)
            return button
        }, update: { view in
            view.setAssignment(label, commandName: commandName, record: record, rowActions: rowActions)
            view.recordClick = recordClick
            view.dismissPrompt = dismissPrompt
            view.contentTintColor = FabricColor.color(.fixed(label == L10n.shortcutsUnbound() ? .metaText : .nameText), contrast: contrast)
        })
        .background {
            RoundedRectangle(cornerRadius: 5)
                .fill(contrast.colour(hovered ? .iconButtonHover : .suggestionKeycap))
        }
        .prefsPointer { hovered = $0 }
        .help(L10n.shortcutsRecord())
    }
}

/// Captures a key in the Settings window's normal event path.
package final class ShortcutRecorderButton: ActionButtonView, NativeControlSizing {
    /// Set by its form container: the title sets the recorder's width, so a new title has the container measure it again.
    package var sizeChanged: (() -> Void)?
    /// Whether activation has opened the recording session.
    private var recording = false
    /// The label to restore after recording.
    private var assignment = ""
    /// The command name VoiceOver reads before the button's current state.
    private var commandName = ""
    /// The Settings action that receives one candidate.
    private var record: (MenuKeyEquivalent) -> Void = { _ in }
    /// The currently available controls for this row.
    private var rowActions: [ShortcutEditorRowAction: () -> Void] = [:]

    /// Installs the native activation action.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        reach = .local
        bezelStyle = .rounded
        isBordered = false
        font = FabricFont.font(.prefsBody)
        setButtonType(.momentaryChange)
        setAccessibilityRole(.button)
        cell?.setAccessibilityRole(.button)
        target = self
        action = #selector(beginRecording)
    }

    /// Builds views in code only.
    package required init?(coder: NSCoder) { nil }

    /// VoiceOver's press: answered first, recording started on the next turn of the main queue. Starting to record makes the
    /// recorder the first responder, and doing that inside the press made AppKit answer the client AXError -25205 in some
    /// runs; the override also has AppKit list the press among the recorder's actions, where K6 found none.
    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else {
            return false
        }
        DispatchQueue.main.async {
            self.performClick(nil)
        }
        return true
    }

    /// Recording can take focus even with system keyboard navigation turned off.
    override package var acceptsFirstResponder: Bool { true }

    /// Leave a full click target around even a single key. Keep the same height while recording.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: max(52, super.intrinsicContentSize.width + 20), height: 30)
    }

    /// Shows the live binding unless the button is waiting for a key.
    func setAssignment(
        _ title: String, commandName: String, record: @escaping (MenuKeyEquivalent) -> Void,
        rowActions: [ShortcutEditorRowAction: () -> Void]
    ) {
        assignment = title
        self.commandName = commandName
        self.record = record
        self.rowActions = rowActions
        if !recording { showTitle(title) }
    }

    /// Uses the same active controls as the focused row's buttons.
    package func action(for choice: ShortcutEditorRowAction) -> (() -> Void)? {
        guard !recording else { return nil }
        return choice == .record ? beginRecording : rowActions[choice]
    }

    /// Shows and announces the current key or recording state.
    private func showTitle(_ title: String) {
        let changed = self.title != title
        self.title = title
        let spoken = commandName + " " + title
        setAccessibilityLabel(spoken)
        cell?.setAccessibilityLabel(spoken)
        if changed { sizeChanged?() }
    }

    /// Starts recording with this button as the first responder.
    @objc private func beginRecording() {
        guard let host = FormKit.window(of: self), host.makeFirstResponder(self) else { return }
        dismissPrompt?()
        recording = true
        showTitle(L10n.shortcutsRecord())
    }

    /// Records a key before AppKit performs an existing menu action.
    package func recordIfActive(_ event: NSEvent) -> Bool {
        if !recording, SheetWindow.isPlainEscape(event), let dismissPrompt {
            dismissPrompt()
            return true
        }
        guard recording, event.type == .keyDown else { return false }
        recording = false
        showTitle(assignment)
        let modifiers = MenuModifiers(event.modifierFlags)
        guard let raw = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
              !raw.isEmpty, raw != "\u{1b}" || !modifiers.isEmpty else { return true }
        record(MenuKeyEquivalent(raw.lowercased(), modifiers))
        return true
    }

    var recordClick: ((MenuModifiers) -> Void)?
    var dismissPrompt: (() -> Void)?

    override package func mouseDown(with event: NSEvent) {
        let modifiers = MenuModifiers(event.modifierFlags)
        guard recording, let recordClick, !modifiers.isEmpty else {
            super.mouseDown(with: event)
            return
        }
        recording = false
        showTitle(assignment)
        recordClick(modifiers)
    }

    /// Records an unmodified key through the button's ordinary key event.
    override package func keyDown(with event: NSEvent) {
        if !recordIfActive(event) { super.keyDown(with: event) }
    }

    /// Cancels recording when focus leaves the control.
    override package func resignFirstResponder() -> Bool {
        recording = false
        showTitle(assignment)
        return super.resignFirstResponder()
    }
}
