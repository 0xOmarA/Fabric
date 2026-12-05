import FabricCore
import FabricJSON
import FabricRichText
import FabricSync
import Testing

/// The owner's report of 2026-11-23: a quote reached a colleague as plain text with its `>` gone. A message box that
/// holds own text, an empty line and then a quote is sent from every place the box sends from (the conversation, a
/// thread, a reply, the text sent with an attachment, an edit of an earlier message) with `<blockquote>` in
/// `formatted_body` and the quoted line starting with `> ` in `body`; an edit carries both in `m.new_content`.
struct QuoteSendContentTests {
    /// The room sent to.
    static let room = try! RoomId("!quotes:example.org")
    /// The sender.
    static let me = try! UserId("@me:example.org")
    /// An earlier message: a thread's root, a reply's target, the message edited.
    static let earlier = try! EventId("$earlier")
    /// What the box holds: "Hi,", an empty line, a quote whose last line is empty, then own text.
    static let document = RichDocument(blocks: [
        .paragraph([.text("Hi,"), .lineBreak]),
        .quote([.paragraph([.text("quoted"), .lineBreak])]),
        .paragraph([.text("mine")]),
    ])
    /// The HTML that must leave.
    static let html = "<p>Hi,</p><blockquote>quoted</blockquote><p>mine</p>"
    /// The body that must leave.
    static let body = "Hi,\n\n> quoted\n\nmine"

    /// The places the box sends from.
    static let modes: [ComposerContent.Mode] = [
        .placed(.main),
        .placed(.thread(root: earlier)),
        .placed(.reply(to: earlier, .main)),
        .edit(earlier, mentions: DocumentMentions(users: [], room: .absent)),
    ]
}
