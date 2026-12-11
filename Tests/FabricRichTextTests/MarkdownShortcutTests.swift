import Testing

@testable import FabricRichText

/// Markdown as visible shortcuts (ES 1.7.7, RENDER-03, C98).
///
/// Weaker oracle (ES 4.2): the expected documents follow the trigger rules of ES 1.7.7; the wire effect of
/// what the composer sends is checked against nio in `ComposerInteropTests`.
struct MarkdownShortcutTests {
    /// One typing case.
    struct Case: Sendable, CustomTestStringConvertible {
        /// What the case shows.
        let rule: String
        /// The characters typed.
        let typed: String
        /// The dump of the composer's document.
        let golden: String

        /// The rule, as the argument label.
        var testDescription: String { rule }
    }

    /// The cases, typed with the default settings.
    static let cases: [Case] = [
        Case(rule: "double asterisks make bold", typed: "**bold** text", golden: #"p(b("bold") " text")"#),
        Case(rule: "single asterisks and underscores make italic", typed: "*it* and _it_", golden: #"p(i("it") " and " i("it"))"#),
        Case(rule: "underscores inside a word stay literal", typed: "snake_case_name", golden: #"p("snake_case_name")"#),
        Case(rule: "underscores inside a URL stay literal", typed: "https://x.org/a_b_c_ end", golden: #"p("https://x.org/a_b_c_ end")"#),
        Case(rule: "tildes strike, backticks make code", typed: "~~gone~~ `x_y_z`", golden: #"p(s("gone") " " c("x_y_z"))"#),
        Case(rule: "a link with an allowlisted scheme", typed: "[site](https://example.org)", golden: #"p(a<https://example.org>("site"))"#),
        Case(rule: "a link with another scheme stays literal", typed: "[bad](javascript:x)", golden: #"p("[bad](javascript:x)")"#),
        Case(rule: "a delimiter followed by a letter is not a shortcut", typed: "*a*b", golden: #"p("*a*b")"#),
        Case(rule: "spaces inside delimiters are not a shortcut", typed: "a * b * c", golden: #"p("a * b * c")"#),
        Case(rule: "dash and space start a bullet", typed: "- one\n- two", golden: #"ul[[p("one")] [p("two")]]"#),
        Case(rule: "a number and a dot start a numbered list from that number", typed: "3. three\n4. four", golden: #"ol3[[p("three")] [p("four")]]"#),
        Case(rule: "a greater-than sign starts a quote", typed: "> quoted\n> more", golden: #"quote[p("quoted" br "more")]"#),
        Case(rule: "hashes with no space stay literal", typed: "#general", golden: "p(\"#general\")"),
        Case(rule: "hashes midline stay literal", typed: "see ## Title", golden: #"p("see ## Title")"#),
        Case(rule: "a heading marker inside code stays literal", typed: "```\n## Title\n```\nafter", golden: "code\"## Title\" p(\"after\")"),
        Case(rule: "a fence then Return starts a code block", typed: "```swift\nlet x = *1*\n```\nafter", golden: #"code<swift>"let x = *1*" p("after")"#),
        Case(rule: "raw HTML, link references and LaTeX are text", typed: "<client> [a]:[b] $$x$$ %(message)s", golden: #"p("<client> [a]:[b] $$x$$ %(message)s")"#),
        Case(rule: "lines join with line breaks, blank lines stay", typed: "a\n\nb", golden: #"p("a" br br "b")"#),
    ]

    /// Every case types into its golden document.
    @Test(arguments: cases) func typingAppliesShortcutsVisibly(_ entry: Case) {
        // Arrange
        let typed = entry.typed

        // Act
        let document = MarkdownShortcuts.document(typing: typed, settings: .standard)

        // Assert
        #expect(DocumentDump.dump(document) == entry.golden)
    }

    /// Each supported heading level is recognized at a paragraph start by default.
    @Test func headingMarkersUseTheCorrespondingLevel() {
        let document = MarkdownShortcuts.document(
            typing: "# One\n## Two\n### Three\n#### Four\n##### Five\n###### Six\n####### Literal", settings: .standard)
        #expect(DocumentDump.dump(document) == "h1(\"One\") h2(\"Two\") h3(\"Three\") h4(\"Four\") h5(\"Five\") h6(\"Six\") p(\"####### Literal\")")
    }

    @Test func theHeadingSwitchStillLeavesHashesLiteral() {
        let settings = ShortcutSettings(formatAsYouType: .enabled, headings: .disabled)
        #expect(DocumentDump.dump(MarkdownShortcuts.document(typing: "## Title", settings: settings)) == "p(\"## Title\")")
    }

    /// With "Format as you type" off, nothing is converted.
    @Test func formatAsYouTypeOffKeepsEveryCharacter() {
        // Arrange
        let settings = ShortcutSettings(formatAsYouType: .disabled, headings: .enabled)

        // Act
        let document = MarkdownShortcuts.document(typing: "- **x**", settings: settings)

        // Assert
        #expect(DocumentDump.dump(document) == #"p("- **x**")"#)
    }

    /// The composer's API reports UTF-16 ranges: an emoji before the shortcut counts two units.
    @Test func inlineShortcutReportsUTF16Ranges() {
        // Arrange
        let paragraph = "\u{1F600} a **b**"

        // Act
        let result = MarkdownShortcuts.inlineShortcut(in: paragraph, caret: paragraph.utf16.count, opaque: [], settings: .standard)

        // Assert
        #expect(result == .format(InlineShortcut(opening: 5..<7, closing: 8..<10, content: 7..<8, format: .style(.bold))))
    }

    /// A delimiter inside an opaque range (a pill or a code span) never triggers.
    @Test func delimiterInsideAnOpaqueRangeStaysLiteral() {
        // Arrange
        let paragraph = "*pill* text*"

        // Act
        let result = MarkdownShortcuts.inlineShortcut(in: paragraph, caret: paragraph.utf16.count, opaque: [0..<6], settings: .standard)

        // Assert
        #expect(result == .literal)
    }

    /// The block shortcut API removes the marker and its space.
    @Test func blockShortcutRemovesTheMarker() {
        // Arrange
        let paragraph = "12. "

        // Act
        let result = MarkdownShortcuts.blockShortcut(in: paragraph, typed: " ", settings: .standard)

        // Assert
        #expect(result == .convert(BlockShortcut(marker: 0..<4, block: .numberedItem(try! ListStart(12)))))
    }

    /// Typing 2,000 of one delimiter, about four times the rules' window, converts nothing, and no keystroke hands
    /// the inline rules more than one window plus the delimiter and the lookahead, so a line of any length costs the
    /// same per keystroke (C98): a search from the line's start would hand the rules the whole line.
    @Test(arguments: ["*", "_", "~", "`", ")"]) func typingDelimitersHandsTheRulesAtMostOneWindowPerKeystroke(_ character: String) {
        // Arrange
        let typed = String(repeating: character, count: 2_000)
        var work = TypingWork()

        // Act
        let document = MarkdownShortcuts.document(typing: typed, settings: .standard, work: &work)

        // Assert
        #expect(VisibleText.of(document) == typed)
        #expect(work.ruleRuns == 2_000)
        #expect(work.largestKeystroke == InlineShortcutRules.window + 3)
        #expect(work.unitsHanded <= 2_000 * (InlineShortcutRules.window + 3))
    }

    /// Pasted plain text follows Markdown's marks, puts an empty line between blocks unless both are prose, as Slack lands
    /// a paste, drops the file's closing newline, and leaves text without Markdown to land as it is.
    @Test func pastedMarkdownConvertsWithSlacksBlockSpacing() {
        // Arrange
        let text = "Plain *it*, ~x~ and `c`\n**bold**\n- one\n- two\n> said\n```\ncode\n```\nend\n"

        // Act
        let document = MarkdownShortcuts.document(pasting: text, settings: .standard)
        let literal = MarkdownShortcuts.document(pasting: "just words - here", settings: .standard)

        // Assert
        #expect(document.map(DocumentDump.dump) == #"p("Plain " i("it") ", ~x~ and " c("c") br b("bold")) p() ul[[p("one")] [p("two")]] p() quote[p("said")] p() code"code" p() p("end")"#)
        #expect(literal == nil)
    }

    @Test func authoredBlankLinesAlreadySeparateMarkdownBlocks() {
        let text = "Start\n\n> quote\n\nEnd"
        #expect(MarkdownShortcuts.document(pasting: text, settings: .standard) == MarkdownShortcuts.document(typing: text, settings: .standard))
    }

    @Test func tripleAsterisksProduceBothStyles() {
        let document = MarkdownShortcuts.document(typing: "***both***", settings: .standard)
        #expect(document.blocks == [.paragraph([.styled(.bold, [.styled(.italic, [.text("both")])])])])
    }
}
