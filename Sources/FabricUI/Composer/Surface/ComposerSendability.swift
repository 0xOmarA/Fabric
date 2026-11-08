internal import FabricStrings
package import Foundation

/// Whether Return would send, which is when Send is tinted (DESIGN.md 3.11.7): the field holds non-whitespace text,
/// or one or more chips with none marked too large; and the composer is enabled (not editing a message) and its
/// window is key.
///
/// ```swift
/// send.isTinted = ComposerSendability(text: view.string, chips: 1, tooLargeChips: 0, editing: false, windowIsKey: true).sends
/// ```
nonisolated package struct ComposerSendability: Sendable, Equatable {
    /// Whether the field holds any text that is not whitespace.
    package let hasText: Bool
    /// The attachment chips waiting.
    package let chips: Int
    /// The chips marked too large for the server.
    package let tooLargeChips: Int
    /// Whether a message is being edited in its row, which disables the composer.
    package let editing: Bool
    /// Whether the composer's window is key.
    package let windowIsKey: Bool

    /// The facts of a composer whose field holds `text`.
    package init(text: String, chips: Int, tooLargeChips: Int, editing: Bool, windowIsKey: Bool) {
        hasText = !text.allSatisfy(\.isWhitespace)
        self.chips = chips
        self.tooLargeChips = tooLargeChips
        self.editing = editing
        self.windowIsKey = windowIsKey
    }

    /// Whether Return would send, and Send is tinted.
    package var sends: Bool {
        guard !editing, windowIsKey, tooLargeChips == 0 else {
            return false
        }
        return hasText || chips > 0
    }
}

/// The hint under the composer (DESIGN.md 3.11.11): its words come from the Return key setting the key handling reads,
/// so the key it names as sending is the key that sends.
///
/// ```swift
/// let hint = ReturnHint(setting: view.returnSetting)
/// label.stringValue = hint.text // "Return to send · Shift-Return for a new line"
/// ```
nonisolated package struct ReturnHint: Sendable, Equatable {
    /// The key that sends.
    package let sendKey: String
    /// The key that breaks the line.
    package let newLineKey: String

    /// The hint for `setting`.
    package init(setting: ReturnKeySetting) {
        let plain = L10n.composerKeyReturn()
        let shifted = L10n.composerKeyShiftReturn()
        switch setting {
        case .returnSends:
            sendKey = plain
            newLineKey = shifted
        case .returnInsertsNewline:
            sendKey = shifted
            newLineKey = plain
        }
    }

    /// The sentence.
    package var text: String {
        L10n.composerReturnHint(send: sendKey, newLine: newLineKey)
    }

    /// The ranges of the two key names in `text`, which draw Semibold: the send key's, then the new-line key's.
    package var keyRanges: [NSRange] {
        let sentence = text as NSString
        let send = sentence.range(of: sendKey)
        let rest = NSRange(location: NSMaxRange(send), length: sentence.length - NSMaxRange(send))
        let newLine = sentence.range(of: newLineKey, options: [], range: rest)
        return [send, newLine].filter { $0.location != NSNotFound }
    }
}
