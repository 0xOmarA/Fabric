package import FabricCore
package import FabricJSON
internal import FabricSync

/// The content of an inline reply typed into a notification (PN 1.8.7): an `m.text` message whose body is the
/// typed text, with an `m.thread` relation to the root when the notification belongs to a thread (N19). This is the
/// one runtime file that reads user text out of its wrapper (reveal allowlist, BB 7.3), and only to put it into the
/// command the owner encrypts; it is never logged.
///
/// The relation is part of the content because DC sends the content as given: the send command's `thread` only
/// places the echo in its timeline (`SendThread`). Both come from one `ReplyThread`, so a reply whose echo sits in a
/// thread always reaches the server in that thread, where the sent event withdraws the notification (PN 1.7.8,
/// `pos(T)` counts the newest own event in T).
///
/// ```swift
/// let content = ReplyContent.text(reply, in: .main)        // {"msgtype": "m.text", "body": <text>, "m.mentions": {}}
/// ```
package enum ReplyContent {
    /// Whether `text` holds nothing but white space: such a reply is no message.
    package static func isBlank(_ text: UserText) -> Bool {
        text.revealForDisplay().allSatisfy(\.isWhitespace)
    }

    /// The `m.room.message` content of `text` sent into `thread`, with an empty `m.mentions`: a quick reply has no pills,
    /// and the empty object tells receivers not to fall back to matching the body (`mentions.md` 51 to 54).
    package static func text(_ text: UserText, in thread: ReplyThread) -> JSONObject {
        let message = JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(text.revealForDisplay())),
            JSONObject.Member(key: "m.mentions", value: .object(JSONObject())),
        ])
        return thread.relation.applied(to: message)
    }
}

/// The timeline a quick reply goes into (N19): the room's main timeline, or the thread the notified event belongs to.
///
/// A thread reply names the notified event as its reply fallback (spec "Threading": `is_falling_back` with
/// `m.in_reply_to` the latest thread event the client knows), so clients without threads show what it answers.
package enum ReplyThread: Sendable, Equatable {
    /// The main timeline: no relation.
    case main
    /// The thread of `root`, answering the notified event `notified`.
    case thread(root: EventId, notified: EventId)

    /// The relation of the reply, from the builder composer messages use: none in the main timeline, the plain thread
    /// form falling back to the notified event in a thread.
    var relation: MessageRelation {
        switch self {
        case .main: .none
        case .thread(let root, let notified): .thread(root: root, fallback: notified)
        }
    }

    /// The send command's timeline, where the echo renders (DC 12.2).
    var sendThread: SendThread {
        relation.sendThread
    }
}
