import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Copy, paste and pills (ES 1.8.6 rules 5 and 7, RENDER-10, DESKTOP-07), on private pasteboards so the user's
/// clipboard is never touched.
@MainActor
@Suite(.serialized)
struct ComposerPasteboardTests {
    /// A pasteboard of the test's own, released when the test ends.
    final class TestPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("app.fabric.test.composer.\(UUID().uuidString)"))

        /// Releases the pasteboard.
        deinit {
            board.releaseGlobally()
        }
    }

    /// A pill copied out of the composer is its display name in plain text (what Services and other apps receive) and
    /// a mention in Fabric's private type, which pastes back as the same pill.
    @Test func pillSurvivesServicesAndPasteboardRoundTrip() throws {
        let pasteboard = TestPasteboard()
        let source = ComposerHarness()
        source.type("ask ")
        source.view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: NSRange(location: 4, length: 0))
        source.view.setSelectedRange(NSRange(location: 0, length: 5))
        let target = ComposerHarness()

        pasteboard.board.clearContents()
        _ = source.view.writeSelection(to: pasteboard.board, types: source.view.writablePasteboardTypes)
        let plain = pasteboard.board.string(forType: .string)
        let content = ComposerPasteboard.content(of: pasteboard.board)
        target.view.paste(content, changeCount: pasteboard.board.changeCount)
        let html = try #require(target.actions.htmlToParse.first)
        target.view.insert(RichContent.document(html: html))

        #expect(plain == "ask Alice")
        #expect(target.view.document == RichDocument(blocks: [.paragraph([.text("ask "), .mention(.user(ComposerFixture.alice), [.text("Alice")])])]))
    }

    @Test func aLocalMessageNameNeverBecomesClipboardOrDraftText() throws {
        let room = try RoomId("!room:example.org")
        let address = "https://matrix.to/#/!room:example.org/$post?via=example.org"
        let typography = ComposerTypography(pointSize: 14) { $0 == room ? UserText("Private planning") : nil }
        let view = ComposerTextView(typography: typography)
        view.setTextSize(16)
        view.paste(.plain(address), changeCount: 1)
        #expect(view.string.utf16.count == 1)
        #expect(view.attributedString().containsAttachments)
        #expect(OutgoingText(draft: view.document, names: NoMentionNames()).body == address)
        let board = TestPasteboard()
        view.selectAll(nil)
        _ = view.writeSelection(to: board.board, types: view.writablePasteboardTypes)
        #expect(board.board.string(forType: .string) == address)
        let html = try #require(board.board.string(forType: .html))
        #expect(!html.contains("Private planning"))
        let restored = ComposerSerializer.attributedString(from: RichContent.document(html: html), typography: typography)
        #expect(restored.length == 1)
        #expect(ComposerSerializer.document(from: restored) == view.document)

        let literal = ComposerTextView(typography: typography)
        literal.pasteboardForReading = { board.board }
        literal.pasteAsPlainText(nil)
        #expect(literal.string == address)
        let unknown = ComposerTextView(typography: .standard)
        unknown.paste(.plain(address), changeCount: 2)
        #expect(unknown.string == address)
        let coded = ComposerTextView(typography: typography)
        coded.insert(RichDocument(blocks: [.paragraph([.styled(.code, [.text("prefix")])])]))
        coded.setSelectedRange(NSRange(location: 3, length: 0))
        coded.paste(.plain(address), changeCount: 3)
        #expect(coded.string == "pre" + address + "fix")
    }

    /// A pill archives and unarchives with secure coding, target and display text intact.
    @Test func pillArchivesWithSecureCoding() throws {
        let room = try RoomId("!room:example.org")
        let target = MentionTarget.event(.id(room), try EventId("$e"), via: [try ServerName("example.org")])
        let document = RichDocument(blocks: [.paragraph([.mention(target, [.text("that")])])])
        let pill = ComposerSerializer.attributedString(from: document, typography: .standard)
        let classes: [AnyClass] = [NSAttributedString.self, NSTextAttachment.self, NSFont.self, NSColor.self, NSParagraphStyle.self]

        let data = try NSKeyedArchiver.archivedData(withRootObject: pill, requiringSecureCoding: true)
        let restored = try #require(try NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? NSAttributedString)

        #expect(ComposerSerializer.document(from: restored) == document)
    }

    /// Plain text is read as Markdown, as Slack reads a paste, inside a code span stays as typed, and text above 64 KiB is
    /// offered as a file instead.
    @Test func plainTextIsReadAsMarkdownAndLongTextIsOfferedAsAFile() {
        let harness = ComposerHarness()
        let coded = ComposerHarness()
        let long = String(repeating: "x", count: ComposerLimits.pasteAsFileThreshold + 1)
        coded.view.insert(RichDocument(blocks: [.paragraph([.styled(.code, [.text(UserText("a"))])])]))
        coded.view.setSelectedRange(NSRange(location: 0, length: 1))

        harness.view.paste(.plain("**bold** - no list"), changeCount: 1)
        harness.view.paste(.plain(long), changeCount: 2)
        coded.view.paste(.plain("**kept**"), changeCount: 3)

        #expect(harness.text == "bold - no list")
        #expect(harness.actions.offeredFiles == [long])
        #expect(coded.text == "**kept**")
    }

    @Test func pastedHeadingsOnlyStartAtParagraphBoundaries() {
        let empty = ComposerHarness()
        empty.view.paste(.plain("## Heading"), changeCount: 1)
        #expect(empty.view.document == RichDocument(blocks: [.heading(.two, [.text("Heading")])]))

        let partial = ComposerHarness()
        partial.type("Prefix ")
        partial.view.paste(.plain("## inline\n### Next heading"), changeCount: 2)
        #expect(partial.text.hasPrefix("Prefix ## inline"))
        #expect(partial.view.document.blocks.last == .heading(.three, [.text("Next heading")]))
    }

    /// Pasting a Slack reference can create a link, but never a URL containing its label.
    @Test func labelledWebReferenceUsesOnlyTheAddressAsItsDestination() throws {
        let text = "See <https://example.org/orbit|the studio>."
        let url = try LinkURL("https://example.org/orbit")
        let expected = RichDocument(blocks: [.paragraph([.text("See "), .link(url, [.text("the studio")]), .text(".")])])
        let clipboard = ComposerHarness()
        clipboard.view.paste(.plain(text), changeCount: 1)
        let keyboard = ComposerHarness()
        keyboard.type(text)
        #expect(clipboard.view.document == expected)
        #expect(keyboard.view.document == expected)
    }

    /// Command-V links selected text to a plain URL on a private pasteboard.
    @Test func pastingURLLinksSelectedText() {
        let pasteboard = TestPasteboard()
        pasteboard.board.clearContents()
        pasteboard.board.setString("https://example.org", forType: .string)
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.pasteboardForReading = { pasteboard.board }
        keyboard.type("read this")
        keyboard.select(NSRange(location: 5, length: 4))

        let handled = keyboard.shortcut("v", keyCode: 9, [.command])

        #expect(handled)
        #expect(keyboard.view.string == "read this")
        #expect(keyboard.view.formatsCoveringSelection().contains(.link))
        #expect(keyboard.sent.html?.contains("href=\"https://example.org\"") == true)
    }

    /// Slack's Paste and Match Style chord reads the plain text even when the private board contains HTML.
    @Test func pasteAndMatchStyleUsesSlackKeys() {
        let pasteboard = TestPasteboard()
        pasteboard.board.clearContents()
        pasteboard.board.setString("<strong>plain words</strong>", forType: .html)
        pasteboard.board.setString("plain words", forType: .string)
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.pasteboardForReading = { pasteboard.board }

        let handled = keyboard.shortcut("v", keyCode: 9, [.command, .shift])

        #expect(handled)
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("plain words")])]))
        #expect(keyboard.actions.htmlToParse.isEmpty)
    }

    /// RTF is mapped onto the composer's subset: bold stays bold, fonts and colours go.
    @Test func rtfIsMappedOntoTheSubset() throws {
        let harness = ComposerHarness()
        let rich = NSMutableAttributedString(string: "plain ", attributes: [.font: NSFont(name: "Helvetica", size: 30) ?? NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.red])
        rich.append(NSAttributedString(string: "strong", attributes: [.font: NSFont.boldSystemFont(ofSize: 9)]))
        let rtf = try #require(rich.rtf(from: NSRange(location: 0, length: rich.length)))

        harness.view.paste(.rtf(rtf), changeCount: 1)

        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.text("plain "), .styled(.bold, [.text("strong")])])]))
    }

    /// Files pasted become attachments, reported with the pasteboard's change count; HTML is handed over for parsing.
    @Test func filesBecomeAttachmentsAndHTMLIsParsedOffMain() {
        let pasteboard = TestPasteboard()
        let harness = ComposerHarness()
        let file = URL(filePath: "/Users/Shared/report.pdf")
        pasteboard.board.clearContents()
        pasteboard.board.writeObjects([file as NSURL])
        let files = ComposerPasteboard.content(of: pasteboard.board)
        pasteboard.board.clearContents()
        pasteboard.board.setString("<b>hi</b>", forType: .html)
        pasteboard.board.setString("hi", forType: .string)
        let html = ComposerPasteboard.content(of: pasteboard.board)

        harness.view.paste(files, changeCount: 7)
        harness.view.paste(html, changeCount: 8)

        #expect(harness.actions.attachmentPastes == [AttachmentPaste(attachments: [.file(file)], changeCount: 7)])
        #expect(harness.actions.htmlToParse == ["<b>hi</b>"])
        #expect(harness.text.isEmpty)
    }

    @Test(arguments: ["x", "longer replacement", "**yes**"])
    func redoOfPasteLeavesACaretAfterTheReplacement(_ replacement: String) {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("The original date")
        let selection = NSRange(location: 4, length: 8)
        keyboard.select(selection)

        keyboard.view.paste(.plain(replacement), changeCount: 1)
        let after = keyboard.view.selectedRange()
        let text = keyboard.view.string
        keyboard.view.undoManager?.undo()
        let restored = keyboard.view.selectedRange()
        keyboard.view.undoManager?.redo()
        let redone = keyboard.view.selectedRange()
        keyboard.type("!")

        #expect(restored == selection)
        #expect(redone == after)
        #expect(keyboard.view.string == text.replacingOccurrences(of: " date", with: "! date"))
    }

    @Test(arguments: [ComposerFormat.bold, .italic, .strikethrough, .underline, .inlineCode])
    func inlineTogglesAreReversibleAcrossParagraphs(_ format: ComposerFormat) {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.paste(.plain("First\r\nSecond\r\n\r\nThird"), changeCount: 1)
        let all = NSRange(location: 0, length: keyboard.view.string.utf16.count)
        keyboard.select(all)
        let original = keyboard.document

        keyboard.view.applyFormat(format, sender: nil)
        let active = keyboard.view.formatsCoveringSelection()
        keyboard.view.applyFormat(format, sender: nil)

        #expect(active.contains(format))
        #expect(!keyboard.view.formatsCoveringSelection().contains(format))
        #expect(keyboard.view.selectedRange() == all)
        #expect(keyboard.document == original)
    }

    @Test(arguments: ["- one\n- two", "> one\n> two", "```swift\nlet x = 5\n```"])
    func pastedBlocksKeepBothNeighboursOutsideTheBlock(_ input: String) throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("BeforeXafter")
        let selected = NSRange(location: 6, length: 1)
        keyboard.select(selected)
        let block = try #require(MarkdownShortcuts.document(pasting: input, settings: .standard))

        keyboard.view.paste(.plain(input), changeCount: 1)
        let pasted = keyboard.document
        keyboard.view.undoManager?.undo()
        let restored = keyboard.view.selectedRange()
        keyboard.view.undoManager?.redo()
        keyboard.type("!")

        #expect(pasted.blocks == [.paragraph([.text("Before")])] + block.blocks + [.paragraph([.text("after")])])
        #expect(restored == selected)
        #expect(keyboard.document.blocks.last == .paragraph([.text("!after")]))
    }

    @Test(arguments: ["> old", "1. old\n2. item", "```js\nold\n```"])
    func replacingAnEntireMixedDraftDoesNotInheritTheFirstBlock(_ prefix: String) throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.paste(.plain(prefix + "\n\nFooter"), changeCount: 1)
        let selection = NSRange(location: 0, length: keyboard.view.string.utf16.count)
        let original = keyboard.document
        keyboard.select(selection)
        let list = "- Fresh\n- List"

        keyboard.view.paste(.plain(list), changeCount: 2)
        let pasted = keyboard.document
        keyboard.view.undoManager?.undo()
        let restored = keyboard.document
        let selected = keyboard.view.selectedRange()
        keyboard.type("New message")

        #expect(pasted == MarkdownShortcuts.document(pasting: list, settings: .standard))
        #expect(restored == original)
        #expect(selected == selection)
        #expect(keyboard.document.blocks == [.paragraph([.text("New message")])])
    }
}
