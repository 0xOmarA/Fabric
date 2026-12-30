import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Slack's formatting shortcuts in the composer (ES 1.7.7, I18N-06).
@MainActor
@Suite
struct ComposerShortcutTests {
    /// Texts typed with Slack's shortcuts and the document each gives; a newline is Shift-Return.
    nonisolated static let corpus: [(String, RichDocument)] = [
        ("plain words only", RichDocument(blocks: [.paragraph([.text("plain words only")])])),
        ("22. Bring the rest.", RichDocument(blocks: [.paragraph([.text("22. Bring the rest.")])])),
        ("007. Use the side gate.", RichDocument(blocks: [.paragraph([.text("007. Use the side gate.")])])),
        ("*bold* and _italic_ and ~gone~ and `code`", RichDocument(blocks: [.paragraph([
            .styled(.bold, [.text("bold")]), .text(" and "), .styled(.italic, [.text("italic")]), .text(" and "),
            .styled(.strikethrough, [.text("gone")]), .text(" and "), .styled(.code, [.text("code")]),
        ])])),
        ("snake_case_name stays", RichDocument(blocks: [.paragraph([.text("snake_case_name stays")])])),
        ("- one\ntwo", RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]])])),
        ("1. one\ntwo", RichDocument(blocks: [.list(.numbered(start: .one), items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]])])),
        (">quoted line\nsecond", RichDocument(blocks: [.quote([.paragraph([.text("quoted line"), .lineBreak, .text("second")])])])),
        ("```let x = 1\nlet y = 2", RichDocument(blocks: [.codeBlock(.unspecified, UserText("let x = 1\nlet y = 2"))])),
        ("copy :clipboard:", RichDocument(blocks: [.paragraph([.text("copy 📋")])])),
        ("`a*b` then *c*", RichDocument(blocks: [.paragraph([.styled(.code, [.text("a*b")]), .text(" then "), .styled(.bold, [.text("c")])])])),
    ]

    /// A path can sit beside actual emphasis. Preserve the characters as the sender chose them
    /// through both plain paste and individual keystrokes.
    @Test(arguments: ["src/*/Tests/*.swift", "logs/**/2026/*.txt", "/tmp/*/draft/*", #"C:\Build\*\out\*.log"#, "*.jpg *.png"])
    func plainInputPreservesWildcards(_ path: String) {
        let source = "Check \(path) *today*."
        let expected = RichDocument(blocks: [.paragraph([.text("Check \(path) "), .styled(.bold, [.text("today")]), .text(".")])])
        let keyboard = ComposerHarness()
        keyboard.type(source)
        let clipboard = ComposerHarness()
        clipboard.view.paste(.plain(source), changeCount: 1)
        #expect(keyboard.view.document == expected)
        #expect(clipboard.view.document == expected)
    }

    /// Typing each text into the composer gives Slack's document for it.
    @Test(arguments: corpus)
    func typingGivesSlacksDocument(_ text: String, _ expected: RichDocument) {
        let harness = ComposerHarness()

        harness.type(text)

        #expect(harness.view.document == expected)
    }

    @Test func anExplicitNumberedListCanStillStartAtAnotherNumber() throws {
        let harness = ComposerHarness()
        harness.view.toggleComposerNumberedList(nil)
        harness.type("22. Shapes\nSizes")
        let start = try ListStart(22)
        #expect(harness.view.document == RichDocument(blocks: [.list(.numbered(start: start), items: [
            [.paragraph([.text("Shapes")])], [.paragraph([.text("Sizes")])]
        ])]))
    }

    /// The new-line key continues a quote, as Slack's box does, and Backspace on the empty quoted line leaves it.
    @Test func newLineKeyContinuesAQuoteUntilAnEmptyLine() {
        let harness = ComposerHarness()

        harness.type(">quoted line\nsecond\n")
        harness.pressBackspace()
        harness.type("after")

        #expect(harness.view.document == RichDocument(blocks: [.quote([.paragraph([.text("quoted line"), .lineBreak, .text("second")])]), .paragraph([.text("after")])]))
    }

    @Test func typingMarkdownHeadingsChangesTheDraftAndLeavesTheNextLinePlain() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("## ")
        #expect(keyboard.view.string.isEmpty)
        #expect(keyboard.view.paragraphStyleCoveringSelection() == .mediumHeading)
        keyboard.type("Title\n###### Detail\n#general")
        #expect(keyboard.document == RichDocument(blocks: [
            .heading(.two, [.text("Title")]), .heading(.six, [.text("Detail")]), .paragraph([.text("#general")]),
        ]))
    }

    /// One Undo after a shortcut applied restores the literal characters, and the shortcut's result is formatted.
    @Test func oneUndoRestoresTheLiteralCharacters() {
        let harness = ComposerHarness()
        harness.type("say *hi*")
        let formatted = harness.view.document

        harness.undo.undo()

        #expect(formatted == RichDocument(blocks: [.paragraph([.text("say "), .styled(.bold, [.text("hi")])])]))
        #expect(harness.text == "say *hi*")
    }

    /// With "Format as you type" off, every delimiter stays as typed.
    @Test func shortcutsOffKeepEveryCharacter() {
        let harness = ComposerHarness(settings: .off)

        harness.type("- **bold** _it_")

        #expect(harness.text == "- **bold** _it_")
        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.text("- **bold** _it_")])]))
    }

    /// A shortcut applied right after a pill leaves the pill a mention and formats only the typed text.
    @Test func shortcutAfterAPillKeepsThePill() throws {
        let harness = ComposerHarness()
        let alice = try UserId("@alice:example.org")
        harness.view.insertPill(.user(alice), displayText: "Alice", replacing: NSRange(location: 0, length: 0))

        harness.type("*hi*")

        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.mention(.user(alice), [.text("Alice")]), .text(" "), .styled(.bold, [.text("hi")])])]))
    }
}
