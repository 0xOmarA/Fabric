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
/// let content = ReplyContent.text(reply, in: .main)        // {"msgtype": "m.text", "body": <text>}
/// ```
package enum ReplyContent {
    /// The `m.room.message` content of `text` sent into `thread`.
    package static func text(_ text: UserText, in thread: ReplyThread) -> JSONObject {
        let message = [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(text.revealForDisplay()))]
        switch thread {
        case .main:
            return JSONObject(members: message)
        case .thread(let root, let notified):
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "is_falling_back", value: true),
                JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(notified.rawValue)]),
            ])
            return JSONObject(members: message + [JSONObject.Member(key: "m.relates_to", value: .object(relation))])
        }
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

    /// The send command's timeline, where the echo renders (DC 12.2).
    var sendThread: SendThread {
        switch self {
        case .main: .main
        case .thread(let root, _): .thread(root: root)
        }
    }
}
