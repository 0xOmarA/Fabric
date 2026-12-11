import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// The owner's second, third and fifth reports of 2026-11-18: code blocks and quotes trapped the caret, lists did not
/// continue, and a code block outlived deleting everything. Every key is posted to the box's own window, as a person's
/// key reaches it; the test reads the document that would be sent, the marks drawn and the formats the bar shows.
@MainActor
@Suite
struct ComposerBlockKeysTests {
    /// The document of one code block followed by a plain paragraph.
    static func codeThen(_ code: String, _ after: String) -> RichDocument {
        RichDocument(blocks: [.codeBlock(.unspecified, UserText(code)), .paragraph([.text(after)])])
    }

    /// A box holding a code block opened with three backticks, which Slack turns into the block at once, with `code` typed in it.
    static func codeBlock(_ code: String) -> ComposerKeyboard {
        let keyboard = ComposerKeyboard()
        keyboard.type("```")
        keyboard.type(code)
        return keyboard
    }

    /// In a code block Shift-Return adds a line to the block; two more on empty last lines leave it, as Slack's, dropping
    /// the empty lines, and what is typed next is a plain paragraph after it, its box ending above it.
    @Test func newLineKeyThreeTimesLeavesACodeBlock() {
        // Arrange
        let keyboard = Self.codeBlock("a")
        defer { keyboard.close() }

        // Act
        keyboard.press(.returnKey, [.shift])
        keyboard.press(.returnKey, [.shift])
        let inside = keyboard.view.formatsCoveringSelection()
        keyboard.press(.returnKey, [.shift])
        let outside = keyboard.view.formatsCoveringSelection()
        keyboard.type("b")

        // Assert
        #expect(inside.contains(.codeBlock))
        #expect(!outside.contains(.codeBlock))
        #expect(keyboard.document == Self.codeThen("a", "b"))
        #expect(keyboard.marks.filter { $0.kind == .codeBox }.count == 1)
    }

    /// Return sends from a code block, as Slack's Enter does.
    @Test func returnSendsFromACodeBlock() {
        // Arrange
        let keyboard = Self.codeBlock("a")
        defer { keyboard.close() }

        // Act
        keyboard.press(.returnKey)

        // Assert
        #expect(keyboard.actions.sends.count == 1)
    }

    /// Down and Right at the very end of a code block with nothing after it leave it for a plain line after it.
    @Test(arguments: [ComposerKeyboard.Key.down, .right])
    func arrowAtTheEndLeavesACodeBlock(_ key: ComposerKeyboard.Key) {
        // Arrange
        let keyboard = Self.codeBlock("x = 1")
        defer { keyboard.close() }

        // Act
        keyboard.press(key)
        keyboard.type("done")

        // Assert
        #expect(keyboard.document == Self.codeThen("x = 1", "done"))
    }

    /// Backspace in an empty code block takes the block away: the box is plain and the bar shows nothing on.
    @Test func backspaceInAnEmptyCodeBlockRemovesIt() {
        // Arrange
        let keyboard = Self.codeBlock("")
        defer { keyboard.close() }
        let opened = keyboard.view.formatsCoveringSelection()

        // Act
        keyboard.press(.backspace)
        keyboard.type("plain")

        // Assert
        #expect(opened == [.codeBlock])
        #expect(keyboard.marks.isEmpty)
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("plain")])]))
    }

    /// A quote continues with the new-line key and Backspace on its empty last line leaves it, as Slack's; Down at its end
    /// leaves it too.
    @Test func quoteContinuesAndLeaves() {
        // Arrange
        let first = ComposerKeyboard()
        let second = ComposerKeyboard()
        defer {
            first.close()
            second.close()
        }

        // Act
        first.type(">one\ntwo\n")
        first.press(.backspace)
        first.type("after")
        second.type(">one")
        second.press(.down)
        second.type("after")

        // Assert
        #expect(first.document == RichDocument(blocks: [.quote([.paragraph([.text("one"), .lineBreak, .text("two")])]), .paragraph([.text("after")])]))
        #expect(second.document == RichDocument(blocks: [.quote([.paragraph([.text("one")])]), .paragraph([.text("after")])]))
    }

    @Test(arguments: [ReturnKeySetting.returnSends, .returnInsertsNewline])
    func theSecondNewlineLeavesTheQuote(setting: ReturnKeySetting) {
        // Arrange
        let keyboard = ComposerKeyboard(returnSetting: setting)
        defer { keyboard.close() }
        let modifiers: NSEvent.ModifierFlags = setting == .returnSends ? .shift : []
        keyboard.type(">Hello World")

        // Act
        keyboard.press(.returnKey, modifiers)
        let stillQuoted = keyboard.view.formatsCoveringSelection().contains(.quote)
        keyboard.press(.returnKey, modifiers)
        let leftQuote = !keyboard.view.formatsCoveringSelection().contains(.quote)
        keyboard.type("Outside the quote")

        // Assert
        #expect(stillQuoted)
        #expect(leftQuote)
        #expect(keyboard.actions.sends.isEmpty)
        #expect(keyboard.document == RichDocument(blocks: [.quote([.paragraph([.text("Hello World")])]), .paragraph([.text("Outside the quote")])]))
    }

    /// Backspace at the start of a quote's first line takes the line out of the quote.
    @Test func backspaceAtAQuotesStartRemovesTheQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type(">hello")

        // Act
        keyboard.select(NSRange(location: 0, length: 0))
        keyboard.press(.backspace)

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("hello")])]))
        #expect(keyboard.marks.isEmpty)
    }

    @Test(arguments: [">", "- ", "1. "])
    func removingTheFirstMarkerKeepsTheCaretBeforeTheText(_ marker: String) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("Before\n" + marker + "A\nB")
        keyboard.select(NSRange(location: 7, length: 0))

        // Act
        keyboard.press(.backspace)
        let caret = keyboard.view.selectedRange()
        keyboard.view.undoManager?.undo()
        let undone = keyboard.view.selectedRange()
        keyboard.view.undoManager?.redo()
        keyboard.type("Added ")

        // Assert
        #expect(caret == NSRange(location: 7, length: 0))
        #expect(undone == caret)
        #expect(keyboard.view.string == "Before\nAdded A\nB")
    }

    /// Return still sends from inside a quote or a list, as in Slack.
    @Test func returnSendsFromAListOrQuote() {
        // Arrange
        let list = ComposerKeyboard()
        let quote = ComposerKeyboard()
        defer {
            list.close()
            quote.close()
        }
        list.type("- item")
        quote.type(">said")

        // Act
        list.press(.returnKey)
        quote.press(.returnKey)

        // Assert
        #expect(list.actions.sends == ["item"])
        #expect(quote.actions.sends == ["said"])
    }

    /// In a list the new-line key starts the next item with the next number; on an empty item it ends the list and the
    /// line after is plain.
    @Test func listContinuesThenEndsOnAnEmptyItem() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("1. one\ntwo\n")
        let third = keyboard.markers
        keyboard.press(.returnKey, [.shift])
        keyboard.type("after")

        // Assert
        #expect(third == ["1.", "2.", "3."])
        #expect(keyboard.markers == ["1.", "2."])
        #expect(
            keyboard.document
                == RichDocument(blocks: [.list(.numbered(start: .one), items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]]), .paragraph([.text("after")])]))
    }

    /// Backspace at the start of an empty item removes its marker: the line is plain and nothing is drawn for it.
    @Test func backspaceOnAnEmptyItemRemovesItsMarker() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- a\n")
        let before = keyboard.markers

        // Act
        keyboard.press(.backspace)
        keyboard.type("b")

        // Assert
        #expect(before == ["\u{2022}", "\u{2022}"])
        #expect(keyboard.markers == ["\u{2022}"])
        #expect(keyboard.document == RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("a")])]]), .paragraph([.text("b")])]))
    }

    /// Tab nests an item under the one before and Shift-Tab brings it back; the new-line key on an empty nested item moves
    /// it out one level before it ends the list.
    @Test func tabAndShiftTabNestAndUnnest() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- a\nb")

        // Act
        keyboard.press(.tab)
        let nested = keyboard.document
        keyboard.press(.backtab)
        let flat = keyboard.document
        keyboard.press(.tab)
        keyboard.press(.returnKey, [.shift])
        keyboard.press(.returnKey, [.shift])
        let outdented = keyboard.markers

        // Assert
        #expect(nested == RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("a")]), .list(.bulleted, items: [[.paragraph([.text("b")])]])]])]))
        #expect(flat == RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("a")])], [.paragraph([.text("b")])]])]))
        #expect(outdented == ["\u{2022}", "\u{25E6}", "\u{2022}"])
        #expect(keyboard.actions.requests.isEmpty)
    }

    /// Nested bullets cycle as the message list's and Slack's do: disc, circle, square, then the disc again.
    @Test func nestedBulletsCycleBackToTheDisc() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- a\nb")

        // Act
        keyboard.press(.tab)
        keyboard.type("\nc")
        keyboard.press(.tab)
        keyboard.type("\nd")
        keyboard.press(.tab)

        // Assert
        #expect(keyboard.markers == ["\u{2022}", "\u{25E6}", "\u{25AA}", "\u{2022}"])
    }

    /// Tab in the middle of a plain sentence keeps the keyboard in the box and types nothing, as Slack's message box does:
    /// the rest of the sentence is typed into the message, and Return sends all of it (A140: Tab moved the keyboard to
    /// search, the rest of the sentence became a search and nothing was sent).
    @Test func tabInASentenceStaysInTheBoxAndTheWholeSentenceIsSent() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("Lunch is at")

        // Act
        keyboard.press(.tab)
        keyboard.type(" noon")
        keyboard.press(.returnKey)

        // Assert
        #expect(keyboard.window.firstResponder === keyboard.view)
        #expect(keyboard.actions.requests.isEmpty, "\(keyboard.actions.requests)")
        #expect(keyboard.actions.sends == ["Lunch is at noon"], "\(keyboard.actions.sends)")
    }

    /// Tab on a first item, which has no item to nest under, does nothing visible: the document stays, and the keyboard
    /// stays in the box.
    @Test func tabOnAFirstItemDoesNothing() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- only")
        let before = keyboard.document

        // Act
        keyboard.press(.tab)
        keyboard.press(.backtab)

        // Assert
        #expect(keyboard.document == before)
        #expect(keyboard.view.string == "only")
        #expect(keyboard.actions.requests.isEmpty)
    }

    /// An emptied box is one plain paragraph with no format on, however it was emptied: Select All and Backspace over a
    /// code block, Backspace to nothing over bold code, a send's clearing, a cleared draft. Typing after it types plain
    /// text, and the bar shows nothing on.
    @Test func anEmptiedBoxIsPlain() {
        // Arrange
        let selected = Self.codeBlock("let a = 1")
        let backspaced = ComposerKeyboard()
        let sent = Self.codeBlock("x")
        let cleared = Self.codeBlock("y")
        defer {
            for keyboard in [selected, backspaced, sent, cleared] {
                keyboard.close()
            }
        }
        backspaced.type(">`q`")

        // Act
        selected.view.selectAll(nil)
        selected.press(.backspace)
        backspaced.backspace(1)
        sent.view.clear()
        cleared.view.setDocument(RichDocument(blocks: []))
        let formats = [selected, backspaced, sent, cleared].map { $0.view.formatsCoveringSelection() }
        for keyboard in [selected, backspaced, sent, cleared] {
            keyboard.type("t")
        }

        // Assert
        #expect(formats.allSatisfy { $0.isEmpty }, "\(formats)")
        for keyboard in [selected, backspaced, sent, cleared] {
            #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("t")])]))
            #expect(keyboard.marks.isEmpty)
        }
    }

    /// Each block step is one undo step, and redo steps forward again: a list's next item, leaving the list, nesting an
    /// item, leaving a code block.
    @Test func eachBlockStepIsOneUndo() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- a")
        let one = keyboard.markers

        // Act
        keyboard.press(.returnKey, [.shift])
        let two = keyboard.markers
        keyboard.press(.returnKey, [.shift])
        let left = keyboard.markers
        keyboard.undo.undo()
        let backInList = keyboard.markers
        keyboard.undo.undo()
        let backToOne = keyboard.markers
        let textAfterTwo = keyboard.view.string
        keyboard.undo.redo()
        let redone = keyboard.markers

        // Assert
        #expect(one == ["\u{2022}"])
        #expect(two == ["\u{2022}", "\u{2022}"])
        #expect(left == ["\u{2022}"])
        #expect(backInList == ["\u{2022}", "\u{2022}"])
        #expect(backToOne == ["\u{2022}"], "\(backToOne)")
        #expect(textAfterTwo == "a")
        #expect(keyboard.view.string == "a\n")
        #expect(redone == ["\u{2022}", "\u{2022}"])
    }

    /// Nesting is one undo step too.
    @Test func nestingIsOneUndo() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- a\nb")
        let flat = keyboard.document

        // Act
        keyboard.press(.tab)
        let nested = keyboard.markers
        keyboard.undo.undo()

        // Assert
        #expect(nested == ["\u{2022}", "\u{25E6}"])
        #expect(keyboard.document == flat)
    }

    /// A fence typed on an empty list item ends the list and opens a code block below it, as in Slack's box.
    @Test func fenceOnAListItemEndsTheList() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- item before fence\n")

        // Act
        keyboard.type("```let x = 1")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .list(.bulleted, items: [[.paragraph([.text("item before fence")])]]),
            .codeBlock(.unspecified, UserText("let x = 1")),
        ]))
    }

    /// A code block opened by a fence and still empty leaves the line above it, its marks and the box's height where the
    /// filled block does, after a list item, plain text and a quote.
    @Test(arguments: ["- item before fence\n", "plain line\n", ">said\n"])
    func anEmptyCodeBlockLaysOutAsAFilledOne(before: String) {
        // Arrange
        let empty = ComposerKeyboard()
        defer { empty.close() }
        let filled = ComposerKeyboard()
        defer { filled.close() }

        // Act
        empty.type(before + "```")
        filled.type(before + "```let x = 1")

        // Assert
        #expect(empty.marks.map(\.rect) == filled.marks.map(\.rect))
        #expect(empty.view.lineBottoms(width: 480).last == filled.view.lineBottoms(width: 480).last)
    }

    /// A line left empty after a code block or a quote sits where its first letter puts it, also once that letter is
    /// deleted, as Slack's empty paragraph does.
    @Test(arguments: [true, false])
    func anEmptyLineAfterABlockLaysOutAsATypedOne(afterCode: Bool) {
        // Arrange
        let keyboards = (0..<3).map { _ in ComposerKeyboard() }
        defer { keyboards.forEach { $0.close() } }
        for keyboard in keyboards {
            if afterCode {
                keyboard.type("line before\n```let x = 1\n")
                keyboard.view.toggleComposerCodeBlock(nil)
            } else {
                keyboard.type("said")
                keyboard.view.toggleComposerQuote(nil)
                keyboard.type("\n")
                keyboard.view.toggleComposerQuote(nil)
            }
        }

        // Act
        keyboards[1].type("l")
        keyboards[2].type("l")
        keyboards[2].backspace(1)

        // Assert
        let (empty, typed, deleted) = (keyboards[0], keyboards[1], keyboards[2])
        #expect(empty.marks.map(\.rect) == typed.marks.map(\.rect))
        #expect(empty.view.lineBottoms(width: 480) == typed.view.lineBottoms(width: 480))
        #expect(deleted.view.lineBottoms(width: 480) == empty.view.lineBottoms(width: 480))
    }

    @Test(arguments: ["> ", "- ", "1. ", "```"])
    func correctingTheOnlyCharacterOnAContinuedLineKeepsItsBlock(_ marker: String) {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type(marker + "first\nx")
        keyboard.press(.backspace)
        keyboard.type("second")
        #expect(keyboard.view.string == "first\nsecond")
        #expect(keyboard.document.blocks.count == 1)
        #expect(!keyboard.view.formatsCoveringSelection().isEmpty)
    }

    @Test func shiftReturnKeepsTheActiveStyleUntilToggledOff() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.toggleComposerBold(nil)
        keyboard.type("first\nsecond")
        keyboard.view.toggleComposerBold(nil)
        keyboard.type(" plain")
        #expect(keyboard.document.blocks == [.paragraph([
            .styled(.bold, [.text("first")]), .lineBreak, .styled(.bold, [.text("second")]), .text(" plain"),
        ])])
    }

    @Test func aQuoteConsumesOnlyOneOptionalSpace() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type(">  indented")
        #expect(keyboard.view.string == " indented")
    }

    @Test(arguments: ["> output", "- option", "1. item", "# title", "```swift"])
    func inlineCodeMarkersStayLiteralAcrossNewlines(_ source: String) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.toggleComposerInlineCode(nil)

        // Act
        keyboard.type(source)
        keyboard.press(.returnKey, [.shift])
        keyboard.type("end")

        // Assert
        #expect(keyboard.view.string == source + "\nend")
        #expect(keyboard.view.formatsCoveringSelection() == [.inlineCode])
        #expect(keyboard.marks.map(\.kind) == [.inlineCode, .inlineCode])
    }

    @Test(arguments: [ComposerKeyboard.Key.backspace, .backtab])
    func promotingABulletContinuesTheNumberedParent(_ key: ComposerKeyboard.Key) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.paste(.plain("1. Ship\n   - Build\n   - Deploy\n2. Check"), changeCount: 1)
        keyboard.select(NSRange(location: 5, length: 0))
        let original = keyboard.document

        // Act
        keyboard.press(key)
        let promoted = keyboard.document
        keyboard.view.undoManager?.undo()

        // Assert
        #expect(promoted == MarkdownShortcuts.document(pasting: "1. Ship\n2. Build\n   - Deploy\n3. Check", settings: .standard))
        #expect(keyboard.document == original)
    }
}
