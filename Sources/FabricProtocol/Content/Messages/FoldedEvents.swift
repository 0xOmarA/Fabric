/// The kinds of event that are no message of their own: the timeline folds each into the event it relates to and draws
/// no row for it, and the unread count never counts it. What is drawn and what is counted both read this one list, so
/// they cannot differ again: a kind left out of the timeline that still counted kept a conversation unread with no row
/// to read it by (the owner's report R18).
///
/// - By type, once the event can be read: a reaction, a poll's answer and a poll's end in both spellings (MSC3381), and
///   the steps of an in-room verification, whose line the request's row says.
/// - By the relation it carries in the clear, while this Mac cannot decrypt it: a reaction (`m.annotation`), an edit
///   (`m.replace`) and a reference (`m.reference`: a poll's answer or end, a verification step). Such an event draws no
///   "waiting for the key" row that would vanish when the key comes. Once decrypted it is what its payload says: a
///   reaction joins its message, an edit replaces the text, and a message after all is drawn and counts from then. A
///   reply in a thread (`m.thread`) is a message and keeps its row.
///
/// ```swift
/// if FoldedEvents.folds(type: type) || FoldedEvents.foldsUnreadable(relation: relationType) { return .hidden }
/// ```
package enum FoldedEvents {
    /// The types that are no message of their own once readable.
    package static let types: Set<String> = [
        "m.reaction", "m.poll.response", "org.matrix.msc3381.poll.response", "m.poll.end", "org.matrix.msc3381.poll.end",
        "m.key.verification.ready", "m.key.verification.start", "m.key.verification.accept", "m.key.verification.key",
        "m.key.verification.mac", "m.key.verification.done", "m.key.verification.cancel",
    ]

    /// The relations, read from the clear, whose event is no message of its own while it cannot be decrypted.
    package static let unreadableRelations: Set<String> = ["m.annotation", "m.replace", "m.reference"]

    /// Whether an event of `type`, readable, is no message of its own.
    package static func folds(type: String) -> Bool {
        types.contains(type)
    }

    /// Whether an event this Mac cannot decrypt, whose relation in the clear is `relation`, is no message of its own.
    package static func foldsUnreadable(relation: String?) -> Bool {
        relation.map(unreadableRelations.contains) ?? false
    }
}
