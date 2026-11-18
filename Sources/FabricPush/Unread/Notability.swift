package import FabricCore
package import FabricProtocol
internal import FabricJSON

/// Whether an event counts toward a room's unread state (PN 1.6.3; U4).
package enum UnreadEffect: Sendable, Equatable {
    /// Counts.
    case counts
    /// Does not count.
    case doesNotCount(NotCountedReason)
}

/// Why an event does not count.
package enum NotCountedReason: Sendable, Equatable {
    /// Sent by the user.
    case ownEvent
    /// Sender ignored.
    case ignoredSender
    /// Redacted.
    case redacted
    /// A type that never counts (reaction, edit, redaction, call answer/hangup/candidates/negotiate/
    /// select_answer/reject, receipt, most state events).
    case nonCountingType
}

/// Unread effect plus push decision of one event: the only input of counts and the ledger (PN 1.6.3).
///
/// Both halves come from one evaluation with one context, so counts and notifications never disagree about
/// an event. An undecryptable event is classified as its envelope (the envelope rule): it counts while it
/// is undecryptable, and its push decision is the envelope's (`.m.rule.encrypted`,
/// `.m.rule.encrypted_room_one_to_one`), the same decision the ledger presents as a placeholder or in a
/// summary, so a badged undecryptable DM always has a visible notification (attack R1-B13); both are
/// classified again when it decrypts.
package struct Notability: Sendable, Equatable {
    /// Unread effect.
    package let unread: UnreadEffect
    /// Push decision (same evaluator, same context).
    package let push: PushDecision

    /// A classification of the given parts.
    package init(unread: UnreadEffect, push: PushDecision) {
        self.unread = unread
        self.push = push
    }

    /// Classifies one stored event.
    ///
    /// The user's own events and ignored senders' events neither count nor notify (`ignore_users.md`);
    /// redacted events do not count. Otherwise the event counts when its type is a counting type
    /// (`m.room.message` of every msgtype, `m.sticker`, `m.room.encrypted` while undecryptable,
    /// `m.poll.start` and MSC3381's `org.matrix.msc3381.poll.start`, which most clients send, `m.call.invite`, the
    /// `m.room.tombstone` state event) or when its push decision notifies, provisionally included. State events other than the tombstone (membership included) and
    /// relation-only events (edits, reactions, redactions, receipts, the call signalling after the invite)
    /// never count, whatever the rules say, so a room whose newest events are hidden never stays unread.
    package static func classify(
        _ event: PushableEvent, state: EventRedactionState, rules: PushRuleset, context: PushEvaluationContext, ignored: IgnoredUsers
    ) -> Notability {
        guard event.sender != context.ownUserId else {
            return Notability(unread: .doesNotCount(.ownEvent), push: .silent(.ownEvent))
        }
        guard !ignored.contains(event.sender) else {
            return Notability(unread: .doesNotCount(.ignoredSender), push: .silent(.ignoredSender))
        }
        let push = PushEvaluator().evaluate(event, rules: rules, context: context)
        switch state {
        case .redacted:
            return Notability(unread: .doesNotCount(.redacted), push: push)
        case .intact:
            return Notability(unread: UnreadTypes.effect(of: event, push: push), push: push)
        }
    }
}

/// Whether a stored event has been redacted.
package enum EventRedactionState: Sendable, Equatable {
    /// Not redacted.
    case intact
    /// Redacted (its content stripped by the room version's algorithm).
    case redacted
}

/// The senders of `m.ignored_user_list` (`ignore_users.md`).
package struct IgnoredUsers: Sendable, Equatable {
    /// The ignored users.
    package let users: Set<UserId>

    /// No one ignored.
    package static let none = IgnoredUsers(users: [])

    /// The given users.
    package init(users: Set<UserId>) {
        self.users = users
    }

    /// The users of an `m.ignored_user_list` content.
    package init(_ content: IgnoredUserListContent) {
        self.init(users: Set(content.ignoredUsers.map(\.userId)))
    }

    /// Whether `user` is ignored.
    package func contains(_ user: UserId) -> Bool {
        users.contains(user)
    }
}

/// The type rules of PN 1.6.3.
private enum UnreadTypes {
    /// Types that count whatever the rules say, as bytes.
    static let counting = byteSet(["m.room.message", "m.sticker", "m.room.encrypted", "m.poll.start", "org.matrix.msc3381.poll.start", "m.call.invite"])
    /// Types that never count whatever the rules say, as bytes.
    static let neverCounting = byteSet([
        "m.reaction", "m.room.redaction", "m.receipt", "m.call.answer", "m.call.hangup", "m.call.candidates", "m.call.negotiate",
        "m.call.select_answer", "m.call.reject",
    ])
    /// The tombstone type, the one counting state event.
    static let tombstone = Array("m.room.tombstone".utf8)

    /// The unread effect of an intact event from someone else; an event without a string `type` counts only
    /// if it notifies.
    static func effect(of event: PushableEvent, push: PushDecision) -> UnreadEffect {
        let type = event.type.map { Array($0.utf8) }
        switch (event.isState, type) {
        case (true, let type):
            return type == tombstone ? .counts : .doesNotCount(.nonCountingType)
        case (false, let type?) where isEdit(event) || neverCounting.contains(type) || isFolded(event, type: type):
            return .doesNotCount(.nonCountingType)
        case (false, let type?) where counting.contains(type):
            return .counts
        case (false, _):
            return notifies(push) ? .counts : .doesNotCount(.nonCountingType)
        }
    }

    /// The types that are no message of their own (`FoldedEvents`), as bytes.
    static let foldedTypes = byteSet(Array(FoldedEvents.types))
    /// The type of an encrypted event's envelope, as bytes.
    static let encrypted = Array("m.room.encrypted".utf8)

    /// Whether the event is no message of its own, by the list the timeline reads too (`FoldedEvents`): by its type once
    /// readable, and, while it cannot be decrypted, by the relation it carries in the clear. Counting one kept a
    /// conversation unread with no row to read it by (R18); one that decrypts to a message counts by that type.
    private static func isFolded(_ event: PushableEvent, type: [UInt8]) -> Bool {
        if foldedTypes.contains(type) {
            return true
        }
        guard type == encrypted else {
            return false
        }
        switch event.property(at: DottedPath("content.m\\.relates_to.rel_type")) {
        case .value(let view): return FoldedEvents.foldsUnreadable(relation: try? view.string())
        case .identifier, .absent: return false
        }
    }

    /// Byte strings of `texts`, so type checks compare bytes like every identifier.
    private static func byteSet(_ texts: [String]) -> Set<[UInt8]> {
        Set(texts.map { Array($0.utf8) })
    }

    /// Whether the event replaces another (`m.replace`, read from the cleartext relation).
    private static func isEdit(_ event: PushableEvent) -> Bool {
        switch event.property(at: DottedPath("content.m\\.relates_to.rel_type")) {
        case .value(let view): (try? view.string()).map { $0.utf8.elementsEqual("m.replace".utf8) } ?? false
        case .identifier, .absent: false
        }
    }

    /// Whether a decision notifies, provisionally included (the grace's fallback prefers notifying).
    private static func notifies(_ push: PushDecision) -> Bool {
        switch push {
        case .notify, .undetermined(_, .notify): true
        case .silent, .undetermined(_, .silent): false
        }
    }
}
