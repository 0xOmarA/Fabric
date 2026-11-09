@testable import FabricAppRole
import FabricJSON
import Testing

/// What a forwarded copy carries (DESIGN.md 3.8.5): the message's content without what belongs to the original event,
/// mentioning nobody, and nothing at all for a removed message.
struct MessageForwardingTests {
    /// A rich reply that mentioned Bob, with a legacy fallback in both bodies: the copy keeps its text and format, loses
    /// the relation, the fallback lines and the `<mx-reply>` element, and mentions nobody.
    @Test func copyOfAReplyDropsItsRelationFallbackAndMentions() throws {
        // Arrange
        let original: JSONObject = [
            "msgtype": "m.text", "body": "> <@bob:example.org> Who brings it?\n\nI will", "format": "org.matrix.custom.html",
            "formatted_body": "<mx-reply><blockquote>Who brings it?</blockquote></mx-reply>I <b>will</b>",
            "m.relates_to": ["m.in_reply_to": ["event_id": "$question"]], "m.mentions": ["user_ids": ["@bob:example.org"]],
        ]

        // Act
        let copy = try #require(MessageForwarding.copy(of: original, replying: true))

        // Assert
        #expect(copy["body"] == "I will")
        #expect(copy["formatted_body"] == "I <b>will</b>")
        #expect(copy["format"] == "org.matrix.custom.html")
        #expect(copy["msgtype"] == "m.text")
        #expect(copy["m.relates_to"] == nil)
        #expect(copy["m.mentions"] == .object(JSONObject()))
    }

    /// A message that replies to nothing keeps a leading quote of its own; an edit's leftovers and a removed message's
    /// empty content are not forwarded.
    @Test func copyKeepsAnOwnQuoteAndRefusesARemovedMessage() throws {
        // Arrange
        let quoting: JSONObject = ["msgtype": "m.text", "body": "> a quote\n\nmy words", "m.new_content": ["body": "stale"]]
        let removed = JSONObject()

        // Act
        let copy = try #require(MessageForwarding.copy(of: quoting, replying: false))
        let none = MessageForwarding.copy(of: removed, replying: false)

        // Assert
        #expect(copy["body"] == "> a quote\n\nmy words")
        #expect(copy["m.new_content"] == nil)
        #expect(none == nil)
    }
}
