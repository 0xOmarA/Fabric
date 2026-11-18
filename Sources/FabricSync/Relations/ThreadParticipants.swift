package import FabricCore
package import FabricStore

/// The people of one thread, as the Threads tab's card names them (R8; Slack's card in its Threads view names who took
/// part beside the conversation's name): the root's sender, then each person who replied, in the order of their first
/// reply, each once. The account itself is moved to the end, where the card says "you". A reply counts while its thread
/// relation is valid (`event_relation.validity = 1`): a removed reply or one whose relation is invalid names nobody.
///
/// Reading the people sends nothing and marks nothing read; it reads the relations index and the event table, one
/// thread at a time (`event_relation_target`), so its cost is that thread's replies.
///
/// ```swift
/// let people = try ThreadParticipants.of(root: root, own: account, in: snapshot)   // [ava, ben, me]
/// ```
package enum ThreadParticipants {
    /// The people of the thread rooted at `root`, with `own` last when they took part; none when the store does not know
    /// the root.
    package static func of(root: EventId, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId] {
        guard case .interned(let reference) = try snapshot.lookup(root) else {
            return []
        }
        let senders = try snapshot.query(ThreadParticipantQuery.rootSender, reference.nid) + snapshot.query(ThreadParticipantQuery.replySenders, reference.nid)
        var seen = Set<UserNid>()
        var people: [UserId] = []
        for sender in senders where seen.insert(sender).inserted {
            if case .interned(let user) = try snapshot.identifier(of: sender) {
                people.append(user)
            }
        }
        return ordered(people, own: own)
    }

    /// `people` with `own` moved to the end, the others in their order.
    static func ordered(_ people: [UserId], own: UserId) -> [UserId] {
        people.filter { $0 != own } + (people.contains(own) ? [own] : [])
    }
}

/// The senders of a thread's root and replies (ordinary: once per card read).
enum ThreadParticipantQuery: StoreQuery {
    /// The root's sender.
    case rootSender
    /// The senders of the valid thread replies to the root, oldest first (`event_relation_target`).
    case replySenders

    /// The root's integer.
    typealias Bindings = EventNid
    /// A sender.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .rootSender:
            "SELECT sender_nid FROM event WHERE event_nid = ?"
        case .replySenders:
            "SELECT sender_nid FROM event_relation WHERE target_nid = ? AND rel_type = 3 AND validity = 1 ORDER BY order_ts, relating_nid"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per card read.
    var heat: StatementHeat { .ordinary }
}
