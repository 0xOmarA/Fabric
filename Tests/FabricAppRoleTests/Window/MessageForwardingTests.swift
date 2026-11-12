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
        #expect(copy["formatted_body"] == "I <strong>will</strong>")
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

    /// Every way a sender may write the HTML fallback, in a reply and in a message that replies to nothing: the copy's
    /// HTML holds none of the quote, as the timeline's sanitiser draws none of it, and keeps the words the row shows.
    @Test(arguments: [
        ForwardedFallback(name: "upper case", html: "<MX-REPLY><blockquote>secret</blockquote></MX-REPLY>my words", replying: true),
        ForwardedFallback(name: "mixed case", html: "<Mx-Reply><blockquote>secret</blockquote></mX-rEPLY>my words", replying: true),
        ForwardedFallback(
            name: "attributes", html: "<mx-reply data-x=\"1\" class='q'><blockquote>secret</blockquote></mx-reply>my words", replying: true),
        ForwardedFallback(name: "leading whitespace", html: "\n  <mx-reply><blockquote>secret</blockquote></mx-reply>my words", replying: true),
        ForwardedFallback(name: "after content", html: "my words<mx-reply><blockquote>secret</blockquote></mx-reply>", replying: true),
        ForwardedFallback(name: "nested", html: "<p>my words<span><mx-reply>secret</mx-reply></span></p>", replying: true),
        ForwardedFallback(name: "replying to nothing", html: "<mx-reply><blockquote>secret</blockquote></mx-reply>my words", replying: false),
        ForwardedFallback(name: "upper case, replying to nothing", html: "<MX-REPLY>secret</MX-REPLY>my words", replying: false),
    ])
    func copyLosesEveryReplyElement(_ fallback: ForwardedFallback) throws {
        // Arrange
        let original: JSONObject = [
            "msgtype": "m.text", "body": "> <@bob:example.org> secret\n\nmy words", "format": "org.matrix.custom.html",
            "formatted_body": .string(fallback.html),
        ]

        // Act
        let copy = try #require(MessageForwarding.copy(of: original, replying: fallback.replying))

        // Assert
        let html = try #require(copy["formatted_body"].flatMap { if case .string(let text) = $0 { text } else { nil } })
        #expect(!html.lowercased().contains("secret"), "\(fallback.name): \(html)")
        #expect(!html.lowercased().contains("mx-reply"), "\(fallback.name): \(html)")
        #expect(html.contains("my words"), "\(fallback.name): \(html)")
        #expect(copy["body"] == "my words", "\(fallback.name)")
        #expect(copy["format"] == "org.matrix.custom.html")
    }

    /// HTML that is nothing but the fallback leaves the copy with no HTML at all: a reply's copy is its stripped body,
    /// and a message that replies to nothing keeps its body as its row shows it (the row falls back to the body).
    @Test func copyOfOnlyAFallbackDropsTheHTML() throws {
        // Arrange
        let original: JSONObject = [
            "msgtype": "m.text", "body": "> <@bob:example.org> secret\n\nmy words", "format": "org.matrix.custom.html",
            "formatted_body": "<mx-reply><blockquote>secret</blockquote></mx-reply>",
        ]

        // Act
        let reply = try #require(MessageForwarding.copy(of: original, replying: true))
        let standalone = try #require(MessageForwarding.copy(of: original, replying: false))

        // Assert
        #expect(reply["formatted_body"] == nil)
        #expect(reply["format"] == nil)
        #expect(reply["body"] == "my words")
        #expect(standalone["formatted_body"] == nil)
        #expect(standalone["format"] == nil)
        #expect(standalone["body"] == "> <@bob:example.org> secret\n\nmy words")
    }

    /// HTML without a fallback is sent on exactly as written, whatever the relation.
    @Test func copyKeepsHTMLWithoutAFallbackAsWritten() throws {
        // Arrange
        let original: JSONObject = [
            "msgtype": "m.text", "body": "my words", "format": "org.matrix.custom.html", "formatted_body": "<b>my</b> words",
        ]

        // Act
        let copy = try #require(MessageForwarding.copy(of: original, replying: true))

        // Assert
        #expect(copy["formatted_body"] == "<b>my</b> words")
    }

    /// Bob replied, then edited the reply to "> my quote\n\nmy words": the row shows the edit's new content as a message
    /// that replies to nothing, quote lines included, so the copy keeps them; the unedited reply still loses its
    /// fallback.
    @Test func copyOfAnEditedReplyKeepsTheEditsOwnQuote() throws {
        // Arrange
        let reply: JSONObject = [
            "msgtype": "m.text", "body": "> <@bob:example.org> question\n\nfirst words",
            "m.relates_to": ["m.in_reply_to": ["event_id": "$question"]],
        ]
        let relation = reply["m.relates_to"]
        let edit: JSONObject = ["msgtype": "m.text", "body": "> my quote\n\nmy words"]

        // Act
        let edited = try #require(MessageForwarding.copy(of: reply, relation: relation, edit: edit))
        let unedited = try #require(MessageForwarding.copy(of: reply, relation: relation, edit: nil))

        // Assert
        #expect(edited["body"] == "> my quote\n\nmy words")
        #expect(unedited["body"] == "first words")
    }
}

/// One way of writing the HTML half of a reply fallback.
struct ForwardedFallback: Sendable, CustomTestStringConvertible {
    /// What the case shows.
    let name: String
    /// The formatted body.
    let html: String
    /// Whether the message is a reply.
    let replying: Bool

    var testDescription: String {
        name
    }
}
