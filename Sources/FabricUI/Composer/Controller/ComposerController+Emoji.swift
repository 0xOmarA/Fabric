package import AppKit

extension ComposerController {
    /// Emoji (DESIGN.md 3.11.7, C50): opens the emoji picker as a popover springing from `anchor`, the Emoji cell, drawing
    /// its emoji in the skin tone `preferences` keep; the emoji chosen there is inserted at the caret as text, as typed,
    /// and the picker closes. The field keeps its caret meanwhile. A picker already open from this composer closes first.
    package func openEmojiPicker(from anchor: NSView, preferences: ComposerFormattingPreference) {
        emojiPicker?.close()
        window?.makeFirstResponder(textView)
        let picker = EmojiPickerController(preferences: preferences, presentation: presentation)
        picker.onChoose = { [weak self] emoji in
            self?.insertEmoji(emoji)
        }
        picker.onClose = { [weak self, weak picker] in
            if let self, self.emojiPicker === picker {
                self.emojiPicker = nil
            }
        }
        emojiPicker = picker
        picker.show(from: anchor)
    }

    /// Inserts `emoji` at the caret, replacing the selection, with focus back in the field.
    private func insertEmoji(_ emoji: String) {
        window?.makeFirstResponder(textView)
        textView.insertText(emoji, replacementRange: textView.selectedRange())
    }
}
