import FabricCore
import Testing

@testable import FabricRichText

/// The document an agent's Markdown sends (agent access 6.5, 15.6): the composer's Markdown subset, and pills for the
/// full IDs of current members only, so `m.mentions` names exactly the members the text names.
struct AgentMarkdownTests {
    /// A member's ID becomes their pill wherever a sentence puts it (followed by a colon, a comma, a full stop or the
    /// end), and the document mentions that member once; a stranger's ID, an ID inside a longer server name and `@room`
    /// stay text.
    @Test(arguments: [
        "@bob:example.org: hi", "hi @bob:example.org, there", "thanks @bob:example.org.", "ping @bob:example.org",
    ])
    func memberIDBecomesTheirPill(_ text: String) throws {
        // Arrange
        let bob = try UserId("@bob:example.org")
        let carol = try UserId("@carol:example.org")

        // Act
        let document = AgentMarkdown.document(markdown: UserText(text + " @carol:example.org @bob:example.org.uk @room"), members: [bob])

        // Assert
        let mentions = MentionExtractor.mentions(in: document)
        #expect(mentions.users == [bob])
        #expect(mentions.room == .absent)
        #expect(!mentions.users.contains(carol))
    }

    /// The Markdown subset applies: `**bold**` is bold, and the visible text keeps every character the pill stands for.
    @Test func markdownStylesAndPillsKeepTheVisibleText() throws {
        // Arrange
        let bob = try UserId("@bob:example.org")

        // Act
        let document = AgentMarkdown.document(markdown: UserText("**Yes** @bob:example.org"), members: [bob])

        // Assert
        guard case .paragraph(let inlines) = document.blocks.first else {
            Issue.record("no paragraph")
            return
        }
        #expect(inlines.first == .styled(.bold, [.text(UserText("Yes"))]))
        #expect(inlines.last == .mention(.user(bob), [.text(UserText("@bob:example.org"))]))
        #expect(VisibleText.of(document) == "Yes @bob:example.org")
    }

    /// Text that shows nothing once read is empty; any visible character is not.
    @Test func whitespaceOnlyTextIsEmpty() {
        // Arrange
        let blankText = UserText(" \n \n")
        let writtenText = UserText(" x ")

        // Act
        let blank = AgentMarkdown.isEmpty(AgentMarkdown.document(markdown: blankText, members: []))
        let written = AgentMarkdown.isEmpty(AgentMarkdown.document(markdown: writtenText, members: []))

        // Assert
        #expect(blank)
        #expect(!written)
    }

    /// The candidates are the full IDs the text runs write at a word's start, ending where an identifier may end: before
    /// a colon or a comma, with a port, and inside a longer server name as that longer ID; an ID in inline code, an `@`
    /// inside a word and a name with no server are none.
    @Test func candidatesAreTheFullIDsTheTextWrites() throws {
        // Arrange
        let text = UserText("@bob:example.org: hi, @carol:example.org, @dave:example.org:8448 @erin:example.org.uk `@code:example.org` mail@frank:example.org @room @nobody")

        // Act
        let candidates = AgentMarkdown.candidates(in: text)

        // Assert
        #expect(
            candidates
                == Set(try ["@bob:example.org", "@carol:example.org", "@dave:example.org:8448", "@erin:example.org.uk"].map { try UserId($0) }))
    }

    /// A member's ID is a pill wherever it stands among many other `@` words, and the longer of two member IDs that
    /// may both end at one place wins where it is written (`@bob:10.0.0` ends before the `.1` of `@bob:10.0.0.1`): the
    /// lookup at each `@` tries the members' lengths, longest first.
    @Test func longestMemberIDWinsAmongManyAtWords() throws {
        // Arrange
        let short = try UserId("@bob:10.0.0")
        let long = try UserId("@bob:10.0.0.1")
        let text = UserText(String(repeating: "@x ", count: 200) + "@bob:10.0.0.1 and @bob:10.0.0")

        // Act
        let document = AgentMarkdown.document(markdown: text, members: [short, long])

        // Assert
        guard case .paragraph(let inlines) = document.blocks.first else {
            Issue.record("no paragraph")
            return
        }
        let pills = inlines.compactMap { inline -> UserId? in
            guard case .mention(.user(let user), _, _) = inline else {
                return nil
            }
            return user
        }
        #expect(pills == [long, short])
    }
}
