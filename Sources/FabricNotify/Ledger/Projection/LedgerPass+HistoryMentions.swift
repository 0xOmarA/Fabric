internal import FabricCore
internal import FabricJSON
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// Mentions in history (DESIGN.md 3.5.6 "Older mentions"): a message becomes readable on this Mac without ever being a
/// candidate, because it lies below its room's horizon (the initial sign-in's skeleton, a page scrolled back to, a gap
/// filled below the horizon), sits in an island (a jump to an older message), or was decrypted late (a key from the
/// backup, an imported keys file or another device) with no candidate to re-evaluate. A server cannot see inside an
/// encrypted message, so its notifications list never reports such a mention; this step is the only way one reaches the
/// Mentions list.
///
/// The decision is the live one: `LedgerEvaluation`, the account's push rules and the room's push context, as intake
/// evaluates a message arriving now, its highlight the provisional decision's (no later context re-evaluates history); the
/// user's own messages and ignored senders' are silent under it, as they are live. A redacted message is never one: a
/// rule that matches any event of a room would still highlight its stripped envelope.
/// A highlight gets a record of `notify_history` and nothing else: no candidate, no presentation, no sound, no count,
/// no receipt, so the mention never notifies. A record the history holds already (this device's decision, or the
/// server's list) is left as it is, so one message is listed once.
///
/// Cost: it runs in the transaction that stores or decrypts the message, on the writer, never on the main thread; per
/// message one placement or candidate lookup by key and one evaluation (the stored envelope parsed, the plaintext read
/// by key for an encrypted one, the push rules matched), and for a highlight two seeks of the user's own member events
/// (`wasJoined`) and one insert. The room's push context is read once per transaction. It asks the server for nothing.
/// Measured on a debug build of the tests on a loaded Mac (2026-11-16): a first sync's commit of 2,000 messages took
/// about 200 µs more per message, a commit decrypting 1,000 stored messages about 380 µs more per message.
extension LedgerPass {
    /// Records the highlights among `roomId`'s messages that became readable in this transaction without a candidate:
    /// those first placed now that intake does not take (`intaken` says which placements it takes), and those
    /// decrypted now that have no candidate. Only a room the user is joined to records: it is where the message opens.
    mutating func recordHistoryMentions(
        room: RoomNid, roomId: RoomId, membership: OwnMembership, marks: LedgerMarks, intaken: (EventPlacement) -> Bool,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard membership == .joined else {
            return
        }
        var readable = Set<Int64>()
        for id in marks.timelineEvents[roomId] ?? [] {
            guard case .interned(let reference) = try txn.lookup(id), reference.container == room,
                let placement = try TimelineReads.placement(of: reference.nid, in: txn), placement.insertedCommit == commit, !intaken(placement)
            else {
                continue
            }
            readable.insert(reference.nid.value)
        }
        for id in marks.decryptedEvents[roomId] ?? [] {
            guard case .interned(let reference) = try txn.lookup(id), reference.container == room,
                try txn.query(CandidateQuery.bySubject, Parameters(room.value, reference.nid.value)).isEmpty
            else {
                continue
            }
            readable.insert(reference.nid.value)
        }
        for value in readable.sorted() {
            guard let nid = try? EventNid(value), let stored = try EventReads.event(nid, in: txn), stored.redaction != .redacted,
                case .interned(let sender) = try txn.identifier(of: stored.sender)
            else {
                continue
            }
            guard
                let evaluation = try LedgerEvaluation.evaluate(
                    stored, roomId: roomId, sender: sender, account: account, roomFacts: try facts(of: room, in: txn),
                    plaintext: configuration.plaintext, ownUser: configuration.account, in: txn),
                evaluation.mentionsInHistory, let placement = try TimelineReads.placement(of: nid, in: txn),
                try wasJoined(at: placement, room: room, in: txn)
            else {
                continue
            }
            try HistoryStore.recordFromHistory(nid, room: room, roomId: roomId, thread: try EventReads.threadRoot(of: nid, in: txn), in: &txn)
        }
    }
}

extension LedgerPass {
    /// Whether the user was joined when the event at `placement` was sent, as the user's own member events placed around
    /// it in the same sequence say: the nearest earlier one is a join; or, with none earlier, the nearest later one replaced
    /// a join (a profile change, or a leave), its previous membership read from `unsigned.prev_content`, a later join or
    /// invite without it counting as the transition into the room. With none stored around it, the join lies in history
    /// not loaded here, before the event. A server pushes nothing to a user from before their join, and the live path
    /// evaluates nothing below the horizon a join sets, so neither does history: a room's creation and the messages
    /// before the user joined are not mentions of them.
    func wasJoined(at placement: EventPlacement, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        let bindings = Parameters(room, configuration.account.rawValue, placement.sequence, placement.key)
        if let earlier = try txn.query(HistoryOwnMemberQuery.nearestEarlier, bindings).first {
            return earlier.membership == "join"
        }
        guard let later = try txn.query(HistoryOwnMemberQuery.nearestLater, bindings).first else {
            return true
        }
        if let previous = later.previous {
            return previous == "join"
        }
        return later.membership == "leave" || later.membership == "ban"
    }
}

/// The user's own member event placed nearest an event in its sequence, before or after it.
enum HistoryOwnMemberQuery: StoreQuery {
    /// The nearest before the key.
    case nearestEarlier
    /// The nearest after the key.
    case nearestLater

    /// The room, the user's ID as the state key, the sequence and the key.
    typealias Bindings = Parameters<RoomNid, String, SequenceID, [UInt8]>
    /// Its stored bytes, read as its membership and previous membership.
    typealias Row = HistoryOwnMember

    /// The SQL; `event_member_key` narrows to the user's own member events, the outer loop (`CROSS JOIN`), and
    /// `timeline_item_event` finds each one's slot, so no item between the key and the member event is read.
    var sql: StaticString {
        switch self {
        case .nearestEarlier:
            """
            SELECT e.raw FROM event AS e
            CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
            WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND ti.sequence_id = ?3 AND ti.order_key < ?4
            ORDER BY ti.order_key DESC LIMIT 1
            """
        case .nearestLater:
            """
            SELECT e.raw FROM event AS e
            CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
            WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND ti.sequence_id = ?3 AND ti.order_key > ?4
            ORDER BY ti.order_key LIMIT 1
            """
        }
    }
    /// `notify`, reading DC's `event` and `timeline_item`.
    var module: SchemaModuleID { .notify }
    /// Per message found readable in history.
    var heat: StatementHeat { .hot }
}

/// One own member event's membership and, when its `unsigned.prev_content` states it, the membership it replaced.
struct HistoryOwnMember: Sendable, SQLRowDecodable {
    /// `content.membership`, absent when malformed.
    let membership: String?
    /// `unsigned.prev_content.membership`, when stated.
    let previous: String?

    /// Decodes the stored bytes; a member event that does not parse states neither.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let root = try? JSONDocument.parse(try row.blob(0)).root
        membership = try? root?.member("content").member("membership").string()
        previous = try? root?["unsigned"]?.member("prev_content").member("membership").string()
    }
}

extension LedgerEvaluation {
    /// Whether a message read from history is a mention: a readable message (clear or decrypted, not a call or an
    /// alert's request) whose decision, provisional when undetermined, carries the `highlight` tweak.
    var mentionsInHistory: Bool {
        role == .message && form != .undecryptable && provisionalPresentation?.highlight == .highlight
    }
}
