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

/// The hint under the composer while there is text (DESIGN.md 3.11.11), as Slack writes it: "Shift + Return to add a new
/// line" while Return sends. Its words come from the Return key setting the key handling reads, so with Return breaking
/// the line it names the key that sends instead: "Shift + Return to send".
///
/// ```swift
/// let hint = ReturnHint(setting: view.returnSetting)
/// label.stringValue = hint.text // "Shift + Return to add a new line"
/// ```
nonisolated package struct ReturnHint: Sendable, Equatable {
    /// Whether the hint names the key that breaks the line.
    package let namesNewLine: Bool
    /// The key that sends.
    package let sendKey: String
    /// The key that breaks the line.
    package let newLineKey: String

    /// The hint for `setting`.
    package init(setting: ReturnKeySetting, plain: String = L10n.composerKeyReturn(), shifted: String = L10n.composerKeyShiftReturn()) {
        namesNewLine = setting == .returnSends
        switch setting {
        case .returnSends:
            sendKey = plain
            newLineKey = shifted
        case .returnInsertsNewline:
            sendKey = shifted
            newLineKey = plain
        }
    }

    /// The key the hint names: Slack's new-line chord while Return sends, the sending chord otherwise.
    package var shownKey: String {
        namesNewLine ? newLineKey : sendKey
    }

    /// The sentence.
    package var text: String {
        guard !shownKey.isEmpty else { return "" }
        return namesNewLine ? L10n.composerNewLineHint(key: newLineKey) : L10n.composerSendHint(key: sendKey)
    }

    /// The range of the key's name in `text`, which draws bold.
    package var keyRanges: [NSRange] {
        guard !shownKey.isEmpty else { return nil }
        let range = (text as NSString).range(of: shownKey)
        return range.location == NSNotFound ? [] : [range]
    }
}
