import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Edits the composer makes for the user reach the controller once each, as keystrokes do (ES 1.8.6 rules 8 and
/// 11), while the sub-edits of a Markdown shortcut stay silent inside the keystroke's own report.
@MainActor
@Suite
struct ComposerEditReportTests {
    @Test(arguments: [", next", " already here", "  two spaces", "؟", "。", "\nsecond line"])
    func aMentionInsideADraftKeepsItsSurroundings(_ suffix: String) {
        let harness = ComposerHarness()
        harness.type("Hi @al" + suffix)
        let before = harness.text
        harness.view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: NSRange(location: 3, length: 3))
        harness.endEvent()
        #expect(harness.text == "Hi \u{FFFC}" + suffix)
        #expect(harness.view.selectedRange() == NSRange(location: 4, length: 0))
        harness.undo.undo()
        #expect(harness.text == before)
    }

    @Test func aCommandArgumentCanBeginWithPunctuation() {
        let harness = ComposerHarness()
        harness.type("/pl")
        harness.view.insertCompletion("/plain", replacing: NSRange(location: 0, length: 3), command: true)
        harness.type("!")
        #expect(harness.text == "/plain !")
    }

    @Test func punctuationReplacesOnlyTheSpaceJustSuppliedByCompletion() {
        let harness = ComposerHarness()
        harness.type(":wave")
        harness.view.insertCompletion("👋🏽", replacing: NSRange(location: 0, length: 5))
        harness.endEvent()
        harness.type("!")
        #expect(harness.text == "👋🏽!")
        harness.undo.undo()
        #expect(harness.text == "👋🏽 ")
        harness.type("?")
        #expect(harness.text == "👋🏽 ?")
    }

    @Test func mentionCanTakeAPossessiveOrAnExplicitlySeparatedQuote() {
        let harness = ComposerHarness()
        harness.view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: harness.view.selectedRange())
        harness.type("'s notes quote ")
        harness.view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: harness.view.selectedRange())
        harness.type(" 'hello'")
        #expect(harness.text == "\u{FFFC}’s notes quote \u{FFFC} ‘hello’")
    }

    /// An edit the user asks the composer for, applied to a composer holding "hi" with all of it selected.
    enum UserEdit: CaseIterable, CustomTestStringConvertible {
        /// Plain text pasted over the selection.
        case plainPaste
        /// RTF pasted over the selection.
        case rtfPaste
        /// Parsed HTML or Markdown inserted over the selection.
        case documentInsert
        /// An accepted member suggestion.
        case pillAccept
        /// An accepted emoji suggestion.
        case emojiAccept
        /// Format menu: strikethrough.
        case strikethrough
        /// Format menu: inline code.
        case inlineCode
        /// Format menu: quote.
        case quote
        /// Format menu: bulleted list.
        case bulletedList
        /// Format menu: numbered list.
        case numberedList
        /// Format menu: code block.
        case codeBlock
        /// Format menu: a link the user entered.
        case link

        /// The edit in test output.
        var testDescription: String {
            String(describing: self)
        }

        /// Carries the edit out on `view`.
        @MainActor func apply(to view: ComposerTextView) throws {
            let all = NSRange(location: 0, length: 2)
            switch self {
            case .plainPaste: view.paste(.plain("pasted words"), changeCount: 1)
            case .rtfPaste: view.paste(.rtf(try Self.rtf("rich words")), changeCount: 1)
            case .documentInsert: view.insert(RichDocument(blocks: [.paragraph([.styled(.bold, [.text("parsed")])])]))
            case .pillAccept: view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: all)
            case .emojiAccept: view.insertCompletion("🙂", replacing: all)
            case .strikethrough: view.toggleComposerStrikethrough(nil)
            case .inlineCode: view.toggleComposerInlineCode(nil)
            case .quote: view.toggleComposerQuote(nil)
            case .bulletedList: view.toggleComposerBulletedList(nil)
            case .numberedList: view.toggleComposerNumberedList(nil)
            case .codeBlock: view.toggleComposerCodeBlock(nil)
            case .link: view.applyLink(try LinkURL("https://example.org"), to: all)
            }
        }

        /// `text` as RTF.
        private static func rtf(_ text: String) throws -> Data {
            let attributed = NSAttributedString(string: text)
            return try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        }
    }

    /// Each edit changes the document and the controller hears of it exactly once.
    @Test(arguments: UserEdit.allCases)
    func userEditChangesTheDocumentAndIsReportedOnce(_ edit: UserEdit) throws {
        let harness = ComposerHarness()
        harness.type("hi")
        harness.view.setSelectedRange(NSRange(location: 0, length: 2))
        let before = harness.view.document
        let commitsBefore = harness.actions.commits

        try edit.apply(to: harness.view)

        #expect(harness.view.document != before)
        #expect(harness.actions.commits - commitsBefore == 1)
    }

    /// A paste into an empty composer is reported, and so is its Undo, which empties the composer again.
    @Test func pasteAndItsUndoAreEachReported() {
        let harness = ComposerHarness()

        harness.view.paste(.plain("pasted words"), changeCount: 1)
        let afterPaste = harness.actions.commits
        let pasted = harness.text
        harness.endEvent()
        harness.undo.undo()

        #expect(pasted == "pasted words")
        #expect(afterPaste == 1)
        #expect(harness.text.isEmpty)
        #expect(harness.actions.commits == 2)
    }

    /// A keystroke completing a shortcut is reported once, its shortcut's own edits adding no report.
    @Test func shortcutKeystrokeIsReportedOnce() {
        let harness = ComposerHarness()

        harness.type("**b**")

        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.styled(.bold, [.text("b")])])]))
        #expect(harness.actions.commits == 5)
    }

    /// The third backtick of a fence turns the line into a code block at once, as Slack does, and is reported once.
    @Test func fenceBacktickIsReportedOnce() {
        let harness = ComposerHarness()
        harness.type("``")
        let commitsBefore = harness.actions.commits

        harness.type("`")
        let commits = harness.actions.commits - commitsBefore
        harness.type("x")

        #expect(commits == 1)
        #expect(harness.view.document == RichDocument(blocks: [.codeBlock(.unspecified, UserText("x"))]))
    }
}
