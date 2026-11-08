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
}
