internal import FabricCore
internal import FabricStore

/// One open candidate with the two facts of its event the reductions read (PN 1.7.4 step 5): the sender (an ignored
/// sender ends it) and the redaction state.
///
/// A receipt, a read marker or a membership change marks a room, and every marked room's open candidates are reduced.
/// A response that moves receipts in 1,500 rooms reduces 30,000 shown candidates in one segment, so the reduction
/// reads its candidates and these facts in one statement per room rather than the stored event of each candidate,
/// whose bytes it never needs (BB-A22's 200 ms transaction budget).
struct ReducibleCandidateRow: Sendable, SQLRowDecodable {
    /// The candidate.
    let candidate: CandidateRow
    /// Its event's facts, for a timeline candidate whose event is stored; `nil` for an invite.
    let event: ReducibleEventFacts?

    /// Decodes the columns of `ReducibleCandidatesQuery`: the candidate's, then the event's sender and redaction.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        candidate = try CandidateRow(row: row)
        switch (try row.optionalInt64(17), try row.optionalInt64(18)) {
        case (nil, nil): event = nil
        case (.some, .some): event = ReducibleEventFacts(sender: try row.userNid(17), redaction: try row.code(RedactionState.self, 18))
        default: throw row.failure(17, .outOfRange)
        }
    }
}

/// What the reductions read of a candidate's event.
struct ReducibleEventFacts: Sendable, Equatable {
    /// The sender.
    let sender: UserNid
    /// Whether it was redacted.
    let redaction: RedactionState
}

/// Reads a room's open candidates for the reductions.
enum ReducibleCandidatesQuery: StoreQuery {
    /// Every open candidate of the room in stream order, with its event's sender and redaction state.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = ReducibleCandidateRow

    /// The SQL; the candidates are served by `notify_candidate_open`, each event by DC's `event` primary key. Only a
    /// timeline candidate (`source = 1`) joins its event: an invite's subject is a membership epoch, not an event.
    var sql: StaticString {
        """
        SELECT c.room_nid, c.subject_nid, c.source, c.placement, c.thread_kind, c.thread_root_nid, c.stream_order, c.arrival_commit, c.arrival,
               c.episode, c.age_known, c.age_ms, c.state, c.presentation, c.summary_gen, c.summary_rev, c.reason, e.sender_nid, e.redaction
        FROM notify_candidate AS c LEFT JOIN event AS e ON c.source = 1 AND e.event_nid = c.subject_nid
        WHERE c.room_nid = ?1 AND c.state IN (1, 2, 3, 4, 5, 6) ORDER BY c.stream_order
        """
    }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// An ordinary arrival can only retire main alerts at or below the already
/// resolved read boundary. Invites have the empty key and stay in that range.
/// Thread alerts have independent receipts, so always visit them. Two seeks
/// keep the unread suffix out of the join and the decoder.
enum CoveredCandidatesQuery: StoreQuery {
    case ofRoom
    typealias Bindings = Parameters<RoomNid, [UInt8]>
    typealias Row = ReducibleCandidateRow

    var sql: StaticString {
        """
        SELECT c.room_nid, c.subject_nid, c.source, c.placement, c.thread_kind, c.thread_root_nid, c.stream_order, c.arrival_commit, c.arrival,
               c.episode, c.age_known, c.age_ms, c.state, c.presentation, c.summary_gen, c.summary_rev, c.reason, e.sender_nid, e.redaction
        FROM (
            SELECT * FROM notify_candidate INDEXED BY notify_candidate_open
            WHERE room_nid = ?1 AND state IN (1, 2, 3, 4, 5, 6)
              AND thread_kind = 1 AND thread_root_nid IS NULL AND stream_order <= ?2
            UNION ALL
            SELECT * FROM notify_candidate INDEXED BY notify_candidate_open
            WHERE room_nid = ?1 AND state IN (1, 2, 3, 4, 5, 6) AND thread_kind = 2
        ) AS c LEFT JOIN event AS e ON c.source = 1 AND e.event_nid = c.subject_nid
        ORDER BY c.stream_order
        """
    }
    var module: SchemaModuleID { .notify }
    var heat: StatementHeat { .hot }
}
