package import FabricCore
package import FabricJSON

/// Where an outgoing message goes and what it answers, before the thread's fallback target is read (spec "Threading",
/// "Rich replies"; ES 1.8.6). The composer's mode, a media send and a sticker all start from one placement, so text,
/// files and stickers carry the same relation for the same choice.
///
/// ```swift
/// let placement = MessagePlacement.reply(to: event, .thread(root: root))
/// ```
nonisolated package enum MessagePlacement: Sendable, Hashable {
    /// A new message in the main timeline.
    case main
    /// A new message in the thread of `root`.
    case thread(root: EventId)
    /// A reply to `event`, in the main timeline or in the thread of a root.
    case reply(to: EventId, ThreadSelection)

    /// The thread whose latest event a thread message falls back to, when the placement is one: a new thread message,
    /// or a reply to the thread's root itself, which is the thread's plain form (`threading.md` 81 to 107).
    package var fallbackThread: EventId? {
        switch self {
        case .thread(let root): root
        case .reply(let target, .thread(let root)) where target == root: root
        case .main, .reply: nil
        }
    }

    /// The relation of the placement once the thread's fallback target is known: `fallback` is the latest event the
    /// client knows in `fallbackThread` (the root itself when the thread holds no other), and is read only for the
    /// placements that have one.
    package func relation(fallback: ThreadFallbackTarget) -> MessageRelation {
        switch self {
        case .main:
            .none
        case .thread(let root):
            .thread(root: root, fallback: fallback.event(orRoot: root))
        case .reply(let target, .main):
            .reply(to: target)
        case .reply(let target, .thread(let root)) where target == root:
            .thread(root: root, fallback: fallback.event(orRoot: root))
        case .reply(let target, .thread(let root)):
            .threadReply(root: root, to: target)
        }
    }
}

/// The event a thread message's reply fallback names (`threading.md` 98 to 100): the most recent event the client
/// knows in the thread, or the root when the thread holds no other.
nonisolated package enum ThreadFallbackTarget: Sendable, Hashable {
    /// The thread holds no event the fallback may name: the root.
    case root
    /// The newest event of the thread the fallback may name.
    case latest(EventId)

    /// The event named: `latest`'s, else `root`.
    package func event(orRoot root: EventId) -> EventId {
        switch self {
        case .root: root
        case .latest(let event): event
        }
    }
}

/// The relation an outgoing message carries (spec "Threading" 75 to 126, "Rich replies"): the one builder of
/// `m.relates_to` for composer text, media, stickers and locations, so every kind of message sent from one place relates
/// the same way.
///
/// - A new thread message (and a reply to the thread's root) is the plain thread form: `rel_type` `m.thread`, the root,
///   `is_falling_back` true and `m.in_reply_to` the latest thread event, so clients without threads show it as a reply
///   to the most recent message.
/// - A reply inside a thread keeps `is_falling_back` false with `m.in_reply_to` the message it answers.
/// - A reply in the main timeline is `m.in_reply_to` alone.
///
/// ```swift
/// let relation = placement.relation(fallback: .latest(newest))
/// var content = message
/// content["m.relates_to"] = relation.relatesTo.map(JSONValue.object)
/// ```
nonisolated package enum MessageRelation: Sendable, Hashable {
    /// No relation: a main-timeline message.
    case none
    /// A rich reply to `to` in the main timeline.
    case reply(to: EventId)
    /// A plain thread message in the thread of `root`, falling back to `fallback`.
    case thread(root: EventId, fallback: EventId)
    /// A real reply to `to` inside the thread of `root`.
    case threadReply(root: EventId, to: EventId)

    /// The `m.relates_to` object, when the relation has one.
    package var relatesTo: JSONObject? {
        switch self {
        case .none:
            nil
        case .reply(let target):
            JSONObject(members: [JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(target.rawValue)])])
        case .thread(let root, let fallback):
            JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "is_falling_back", value: true),
                JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(fallback.rawValue)]),
            ])
        case .threadReply(let root, let target):
            JSONObject(members: [
                JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(target.rawValue)]),
                JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "is_falling_back", value: false),
            ])
        }
    }

    /// The timeline the echo renders in.
    package var sendThread: SendThread {
        switch self {
        case .none, .reply: .main
        case .thread(let root, _), .threadReply(let root, _): .thread(root: root)
        }
    }

    /// The event a reply answers, which the send records as its target; a plain thread message answers none.
    package var target: SendTarget {
        switch self {
        case .reply(let target), .threadReply(_, let target): .event(target)
        case .none, .thread: .none
        }
    }

    /// `content` with its `m.relates_to` replaced by this relation's (removed for `none`).
    package func applied(to content: JSONObject) -> JSONObject {
        let kept = content.members.filter { $0.key != "m.relates_to" }
        guard let relatesTo else {
            return JSONObject(members: kept)
        }
        return JSONObject(members: kept + [JSONObject.Member(key: "m.relates_to", value: .object(relatesTo))])
    }
}

/// Reading a placement back from an outgoing message's content.
nonisolated extension MessagePlacement {
    /// The placement an outgoing message's `content` was sent with, as `MessageRelation` wrote its `m.relates_to`: a
    /// thread relation answering a message other than its fallback is a reply in the thread, a thread relation falling
    /// back is a new thread message, `m.in_reply_to` alone is a reply in the main timeline, and anything else the main
    /// timeline.
    package static func of(outgoing content: JSONObject) -> MessagePlacement {
        guard case .object(let relation)? = content["m.relates_to"] else {
            return .main
        }
        let replyTarget: EventId? =
            if case .object(let reply)? = relation["m.in_reply_to"], case .string(let target)? = reply["event_id"] { try? EventId(target) } else { nil }
        if relation["rel_type"] == "m.thread" {
            guard case .string(let rootText)? = relation["event_id"], let root = try? EventId(rootText) else {
                return .main
            }
            guard relation["is_falling_back"] != true, let target = replyTarget else {
                return .thread(root: root)
            }
            return .reply(to: target, .thread(root: root))
        }
        if relation["rel_type"] == nil, let target = replyTarget {
            return .reply(to: target, .main)
        }
        return .main
    }
}
