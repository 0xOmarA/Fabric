package import AppKit

extension ComposerController {
    /// Emoji: opens the emoji picker by `anchor`, the Emoji cell, drawing its emoji in the skin tone `preferences` keep and
    /// offering the window's recent reactions as Frequently Used; the emoji chosen there is inserted at the caret as text,
    /// as typed, and the picker closes. The field keeps its caret meanwhile. A picker already open from this composer
    /// closes first.
    package func openEmojiPicker(from anchor: NSView, preferences: ComposerFormattingPreference) {
        emojiPicker?.close()
        window?.makeFirstResponder(textView)
        let recents = (window?.windowController as? any RecentReactionsOwner)?.recentReactions.list ?? []
        let picker = EmojiPickerController(preferences: preferences, presentation: presentation, frequentlyUsed: recents)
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
