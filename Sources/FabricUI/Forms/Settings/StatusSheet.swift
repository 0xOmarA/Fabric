package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricSync
package import SwiftUI

/// Slack's Set a status dialog (⇧⌘Y, the profile menu's Update your status, a profile's Set a status): a 520 pt sheet
/// titled "Set a status" with its close ×, one field led by the emoji glyph that has the keyboard as the sheet opens, and
/// Cancel and Save, the default button, enabled once the text differs from the status set. Return saves, Escape cancels,
/// and saving an empty field clears the status. While Show when I'm online is off the field is disabled with Settings'
/// help line, and a status the server did not take keeps the sheet open with Settings' failure line.
struct StatusSheet: View {
    /// The status set now.
    let current: String
    /// Whether Show when I'm online is on, without which nobody sees a status.
    let enabled: Bool
    /// The same skin tone as the composer and reaction picker.
    let formatting: ComposerFormattingPreference
    /// Writes the typed status and answers whether the server took it.
    let save: (String) async -> Bool
    /// Cancel, the close × and Escape.
    let cancel: () -> Void
    /// The typed status.
    @State private var typed: String
    /// Whether the field has the keyboard, for its focus edge.
    @State private var focused = false
    /// Whether a save is on its way.
    @State private var saving = false
    /// Whether the last save failed.
    @State private var failed = false

    /// A sheet over `current`.
    init(current: String, enabled: Bool, formatting: ComposerFormattingPreference, save: @escaping (String) async -> Bool, cancel: @escaping () -> Void) {
        self.current = current
        self.enabled = enabled
        self.formatting = formatting
        self.save = save
        self.cancel = cancel
        _typed = State(initialValue: current)
    }

    /// The sheet.
    var body: some View {
        let status = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = status.count > PresenceStatusText.maximumCharacters
        let changed = status != current
        // Keep the field and actions still when a paste crosses the length limit.
        let warning = tooLong ? AccountFormCopy.statusTooLong : failed ? AccountFormCopy.statusFailed : nil
        let leading = warning.map { AnyView(PrefsText($0, role: .prefsHelp, colour: .fixed(.metaText))) }
        FormSheet(L10n.statusSheetTitle(), size: .standard, leading: leading, fitsWidth: true, close: cancel) {
            HStack(spacing: StatusSheetMetrics.glyphGap) {
                StatusEmojiButton(formatting: formatting) { emoji, editor in
                    typed = Self.status(typed, choosing: emoji, in: editor)
                    focused = true
                }
                .frame(width: 28, height: 28)
                .padding(.horizontal, -4)
                PrefsTextField(
                    label: L10n.statusSheetTitle(), placeholder: L10n.statusSheetPlaceholder(), text: $typed, focused: $focused,
                    takesFocus: enabled, large: true, submit: commit, exit: cancel)
            }
            .prefsField(focused: focused, large: true)
            .disabled(!enabled || saving)
            if !enabled {
                PrefsText(AccountFormCopy.statusNeedsOnline, role: .prefsHelp, colour: .fixed(.metaText))
            }
        } footer: {
            Button(L10n.statusSheetCancel(), action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.statusSheetCancel())
            Button(L10n.statusSheetSave(), action: commit).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.statusSheetSave()).disabled(!enabled || !changed || saving || tooLong)
        }
    }

    /// Matrix stores one plain-text status. Keep the chosen emoji visible in the editable text,
    /// so clearing the field clears the entire status and the length check counts exactly what we send.
    static func status(_ draft: String, choosing emoji: String, in editor: NSTextView? = nil) -> String {
        var message = draft.drop(while: { $0.isWhitespace })
        if let first = message.first, EmojiTable.entry(for: String(first)) != nil {
            message = message.dropFirst().drop(while: { $0.isWhitespace })
        }
        let prefix = emoji + " "
        guard let editor, editor.isFieldEditor, editor.string == draft, !editor.hasMarkedText() else {
            return prefix + message
        }
        // Treat this like a normal edit. Keep the insertion point in the same part of the
        // message even when replacing a multi-scalar emoji or a skin-tone sequence.
        let removed = draft.utf16.count - message.utf16.count
        let selection = editor.selectedRange()
        let after = prefix.utf16.count + max(0, min(draft.utf16.count, NSMaxRange(selection)) - removed)
        editor.breakUndoCoalescing()
        editor.insertText(prefix, replacementRange: NSRange(location: 0, length: removed))
        editor.breakUndoCoalescing()
        editor.setSelectedRange(NSRange(location: min(editor.string.utf16.count, after), length: 0))
        return editor.string
    }

    /// Saves the trimmed text; the window closes the sheet once the server took it.
    private func commit() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Return can arrive before SwiftUI redraws the Save button after typing or pasting.
        guard enabled, !saving, text != current, text.count <= PresenceStatusText.maximumCharacters else { return }
        saving = true
        failed = false
        Task { @MainActor in
            let took = await save(text)
            saving = false
            failed = !took
        }
    }
}

/// The same searchable picker, key commands and pointer feedback as the message composer.
private struct StatusEmojiButton: NSViewRepresentable {
    let formatting: ComposerFormattingPreference
    let choose: (String, NSTextView?) -> Void
    @Environment(\.fabricContrast) private var contrast

    func makeCoordinator() -> Coordinator { Coordinator(formatting, choose: choose) }

    func makeNSView(context: Context) -> IconButton {
        let button = IconButton(
            image: SlackComposerGlyph.emoji.image(side: StatusSheetMetrics.glyph),
            tint: .metaText, label: L10n.emojiPickerLabel(), keyLoop: .always)
        button.target = context.coordinator
        button.action = #selector(Coordinator.open(_:))
        return button
    }

    func updateNSView(_ button: IconButton, context: Context) {
        context.coordinator.choose = choose
        button.isEnabled = context.environment.isEnabled
        button.contrast = contrast
    }

    static func dismantleNSView(_ button: IconButton, coordinator: Coordinator) {
        coordinator.picker?.close()
    }

    @MainActor
    final class Coordinator: NSObject {
        let formatting: ComposerFormattingPreference
        var choose: (String, NSTextView?) -> Void
        var picker: EmojiPickerController?

        init(_ formatting: ComposerFormattingPreference, choose: @escaping (String, NSTextView?) -> Void) {
            self.formatting = formatting
            self.choose = choose
        }

        @objc func open(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            if let picker {
                picker.close()
                return
            }
            Tooltips.shared.dismiss()
            let picker = EmojiPickerController(preferences: formatting, presentation: .onScreen)
            self.picker = picker
            picker.onChoose = { [weak self, weak sender] emoji in
                guard let sender else { return }
                self?.choose(emoji, FormKit.window(of: sender)?.firstResponder as? NSTextView)
            }
            picker.onClose = { [weak self] in self?.picker = nil }
            picker.show(from: sender, placement: .status)
        }
    }
}

/// The emoji glyph leading the status field.
nonisolated enum StatusSheetMetrics {
    /// The glyph's side.
    static let glyph: CGFloat = 20
    /// Space between the glyph and the text.
    static let glyphGap: CGFloat = 10
}

/// The Set a status sheet for the window's form host.
@MainActor
extension FormHosting {
    /// Set a status over `current`, whose Save hands `save` the trimmed text and whose Cancel, close × and Escape run
    /// `cancel`.
    package static func setStatus(
        current: String, enabled: Bool, formatting: ComposerFormattingPreference,
        save: @escaping (String) async -> Bool, cancel: @escaping () -> Void
    ) -> NSViewController {
        FormSheetHostingController(
            rootView: StatusSheet(current: current, enabled: enabled, formatting: formatting, save: save, cancel: cancel),
            title: L10n.statusSheetTitle(), fittingWidth: SheetShellSize.standard.width)
    }
}
