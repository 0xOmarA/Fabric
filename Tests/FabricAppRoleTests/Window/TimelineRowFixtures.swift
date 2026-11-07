import FabricCore
import FabricRichText
import FabricStore
import FabricSync

@testable import FabricPresentation

/// Timeline rows built from their parts, for the pure window rules that read the rows the timeline shows (Copy's text,
/// Up's newest own message) without a store or a window.
enum TimelineRowFixtures {
    /// The account's user.
    static let me = try! UserId("@me:fabric.test")
    /// Another member.
    static let alice = try! UserId("@alice:fabric.test")

    /// A text message row of `event`, sent by the account when `own` says so (else by Alice), whose content is
    /// `document` and whose `m.mentions` names `mentions`.
    static func message(
        _ event: String, document: RichDocument, own: Bool, mentions: [UserId] = [], at seconds: Int64 = 0
    ) throws -> TimelineItem {
        let id = try EventId(event)
        let item = MessageItem(
            header: try header(id, own: own, at: seconds), style: .text, document: document,
            mentions: DocumentMentions(users: mentions, room: .absent), reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(id)), content: .message(item))
    }

    /// A plain text message row of `event` whose body is `body`.
    static func text(_ event: String, body: String, own: Bool, mentions: [UserId] = [], at seconds: Int64 = 0) throws -> TimelineItem {
        try message(event, document: RichContent.document(plainBody: body), own: own, mentions: mentions, at: seconds)
    }

    /// A redacted row of `event`, sent by the account when `own` says so.
    static func redacted(_ event: String, own: Bool) throws -> TimelineItem {
        let id = try EventId(event)
        return TimelineItem(id: .item(.event(id)), content: .redacted(try header(id, own: own, at: 0)))
    }

    /// A row of `event` still waiting for its keys.
    static func awaitingDecryption(_ event: String) throws -> TimelineItem {
        let id = try EventId(event)
        return TimelineItem(id: .item(.event(id)), content: .awaitingDecryption(try header(id, own: false, at: 0)))
    }

    /// The echo of an own message of kind `kind` still being sent, whose body is `body` when its content has one.
    static func outgoing(_ transaction: String, kind: OutgoingKind, body: String?) throws -> TimelineItem {
        let id = try TransactionId(transaction)
        let echo = OutgoingEchoItem(transaction: id, kind: kind, body: body.map { UserText($0) }, phase: .queued, queue: .waiting)
        return TimelineItem(id: .item(.outgoing(id)), content: .outgoing(echo))
    }

    /// The header of `event`, the account's own when `own` says so, sent `seconds` after a fixed instant.
    static func header(_ event: EventId, own: Bool, at seconds: Int64) throws -> EventHeader {
        EventHeader(
            event: event, sender: own ? me : alice, senderLabel: .named(UserText(own ? "Me" : "Alice")), authorship: own ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000 + seconds * 1_000), time: "09:00", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
    }
}
