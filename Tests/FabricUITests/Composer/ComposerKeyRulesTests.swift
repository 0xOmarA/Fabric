import AppKit
import FabricRichText
import FabricUI
import Testing

/// The composer's key rules (ES 1.8.6 rules 1, 2 and 4) as a table.
@Suite
struct ComposerKeyRulesTests {
    /// One row: a key in a context and the action it must give.
    struct Row: Sendable, CustomTestStringConvertible {
        /// What the row checks.
        let name: String
        /// The key.
        let key: ComposerKey
        /// The context.
        let context: ComposerKeyContext
        /// The expected action.
        let action: ComposerKeyAction

        /// The row's name in test output.
        var testDescription: String { name }
    }

    /// A context with defaults that each row overrides.
    static func context(
        composition: CompositionState = .committed, content: ComposerContentState = .hasText, popup: PopupVisibility = .hidden,
        returnSetting: ReturnKeySetting = .returnSends, caretLine: CaretLine = .ordinary, reply: ReplyState = .none
    ) -> ComposerKeyContext {
        ComposerKeyContext(composition: composition, content: content, popup: popup, returnSetting: returnSetting, caretLine: caretLine, reply: reply)
    }

    /// The table.
    static let rows: [Row] = [
        Row(name: "Return sends", key: .returnKey(.plain), context: context(), action: .send),
        Row(name: "Shift-Return inserts a newline", key: .returnKey(.shift), context: context(), action: .insertNewline),
        Row(name: "Option-Return inserts a newline", key: .returnKey(.option), context: context(), action: .insertNewline),
        Row(name: "swapped Return inserts a newline", key: .returnKey(.plain), context: context(returnSetting: .returnInsertsNewline), action: .insertNewline),
        Row(name: "swapped Shift-Return sends", key: .returnKey(.shift), context: context(returnSetting: .returnInsertsNewline), action: .send),
        Row(name: "Command-Return always sends", key: .returnKey(.command), context: context(caretLine: .insideCodeBlock(.code)), action: .send),
        Row(name: "Return while composing commits", key: .returnKey(.plain), context: context(composition: .composing), action: .commitComposition),
        Row(name: "Escape while composing goes to the input method", key: .escape, context: context(composition: .composing, reply: .replyingOrEditing), action: .passToTextSystem),
        Row(name: "Tab while composing goes to the input method", key: .tab, context: context(composition: .composing), action: .passToTextSystem),
        Row(name: "Return on a fence line sends, as in Slack", key: .returnKey(.plain), context: context(caretLine: .codeFence(.unspecified)), action: .send),
        Row(name: "Shift-Return on a fence opens a code block", key: .returnKey(.shift), context: context(caretLine: .codeFence(.unspecified)), action: .openCodeBlock(.unspecified)),
        Row(name: "Shift-Return on a closing fence ends the block", key: .returnKey(.shift), context: context(caretLine: .insideCodeBlock(.closingFence)), action: .closeCodeBlock),
        Row(name: "Return inside code sends, as in Slack", key: .returnKey(.plain), context: context(caretLine: .insideCodeBlock(.code)), action: .send),
        Row(name: "Up in an empty composer edits", key: .up, context: context(content: .empty), action: .editLastMessage),
        Row(name: "Up with text moves the caret", key: .up, context: context(), action: .passToTextSystem),
        Row(name: "Escape cancels a reply", key: .escape, context: context(reply: .replyingOrEditing), action: .cancelReplyOrEdit),
        Row(name: "Escape otherwise returns focus", key: .escape, context: context(), action: .returnFocus),
        Row(name: "Tab stays in the box", key: .tab, context: context(), action: .ignore),
        Row(name: "Tab in a quote stays in the box", key: .tab, context: context(caretLine: .quote), action: .ignore),
        Row(name: "Shift-Tab moves focus back", key: .backtab, context: context(), action: .moveFocus(.backward)),
        Row(name: "Tab inside code inserts a tab", key: .tab, context: context(caretLine: .insideCodeBlock(.code)), action: .passToTextSystem),
        Row(name: "Up selects the previous suggestion", key: .up, context: context(popup: .visible), action: .popup(.previous)),
        Row(name: "Down selects the next suggestion", key: .down, context: context(popup: .visible), action: .popup(.next)),
        Row(name: "Return accepts a suggestion", key: .returnKey(.plain), context: context(popup: .visible), action: .popup(.accept)),
        Row(name: "Tab accepts a suggestion", key: .tab, context: context(popup: .visible), action: .popup(.accept)),
        Row(name: "Escape dismisses suggestions", key: .escape, context: context(popup: .visible, reply: .replyingOrEditing), action: .popup(.dismiss)),
        Row(name: "Shift-Return with suggestions inserts a newline", key: .returnKey(.shift), context: context(popup: .visible), action: .insertNewline),
    ]

    /// Every row gives its action.
    @Test(arguments: rows)
    func keyGivesItsAction(_ row: Row) {
        // Arrange
        let rules = ComposerKeyRules.self

        // Act
        let action = rules.action(for: row.key, in: row.context)

        // Assert
        #expect(action == row.action)
    }

    /// Selectors and modifiers map to keys as the text system sends them.
    @Test func selectorsMapToKeys() {
        // Arrange
        let plain: NSEvent.ModifierFlags = []

        // Act
        let keys = [
            ComposerKey(#selector(NSResponder.insertNewline(_:)), modifiers: plain),
            ComposerKey(#selector(NSResponder.insertNewline(_:)), modifiers: .shift),
            ComposerKey(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), modifiers: plain),
            ComposerKey(#selector(NSResponder.insertNewline(_:)), modifiers: .command),
            ComposerKey(#selector(NSResponder.cancelOperation(_:)), modifiers: plain),
            ComposerKey(#selector(NSResponder.moveLeft(_:)), modifiers: plain),
        ]

        // Assert
        #expect(keys == [.returnKey(.plain), .returnKey(.shift), .returnKey(.option), .returnKey(.command), .escape, .other])
    }
}
