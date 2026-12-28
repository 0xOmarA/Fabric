internal import FabricCore
internal import FabricStore

// The reads of the summary formula over `outgoing` (DC 3.4, 12.3): the room's send-queue state, its newest
// displayable item, the items a commit created and one item's sealed content, each through the
// `outgoing_room` index or the primary key.

/// A room's send-queue state (DC 12.3): whether any outgoing item is blocked or failed, and whether any item
/// exists (hot, `outgoing_room`). In-room verification items (kind 11) do not count: the flow is what the user
/// sees of them, and their failures go to EI instead of waiting in the room (CR-W7-9). Nor does a refused redaction
/// (kind 5, failed): it left the room's lane as it was refused, and the window's alert is what says it (CR-W14-20). Nor
/// does an item the user cancelled after its file reached the server (phase 8, `withdrawn`): nothing of it is pending.
/// An item held for want of a connection (its intent parked `noConnection`, DESIGN 3.12.3) counts as `failed` whatever its
/// kind, its phase still the queued one it had: a held message, reaction, edit or deletion was not delivered, and goes
/// only through the person's Send Now, so the room is never shown as sending it.
///
/// Two `EXISTS` probes on the room's index, so the read stops at the first matching row and needs no
/// temporary b-tree; a `DISTINCT` over the phases opened and freed one for every summarised room, which made
/// it the costliest read of a room's description during a catch-up.
/// Per summarised room.
enum SendQueueQuery: StoreQuery, SyncStatement {
    /// By room.
    case state

    /// The room and the two phases that make the state `failed`.
    typealias Bindings = Parameters<RoomNid, OutgoingPhaseCode, OutgoingPhaseCode>
    /// The state.
    typealias Row = SendQueueRow

    var sql: StaticString {
        """
        SELECT EXISTS (SELECT 1 FROM outgoing WHERE room_nid = ?1 AND kind <> 11 AND phase IN (?2, ?3) AND NOT (kind = 5 AND phase = ?3))
               OR EXISTS (SELECT 1 FROM outgoing AS o JOIN intent AS i ON i.intent_id = o.intent_id
                          WHERE o.room_nid = ?1 AND o.kind <> 11 AND i.state = 3 AND i.park_reason = '["noConnection"]'),
               EXISTS (SELECT 1 FROM outgoing WHERE room_nid = ?1 AND kind <> 11 AND phase <> 8 AND NOT (kind = 5 AND phase = ?3))
        """
    }

    static func bindings(_ room: RoomNid) -> Bindings {
        Parameters(room, OutgoingPhaseCode.blocked, OutgoingPhaseCode.failed)
    }
}

/// A room's send-queue state as `SendQueueQuery` reads it.
struct SendQueueRow: Sendable, SQLRowDecodable {
    /// `failed` when an item is blocked or failed, `pending` when any other item exists, `empty` otherwise.
    let state: SendQueueState

    /// Decodes the two probes.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state =
            if try row.int64(0) != 0 {
                .failed
            } else if try row.int64(1) != 0 {
                .pending
            } else {
                .empty
            }
    }
}

/// Pending sends for a conversation summary.
enum OutgoingSummarySQL {
    /// The newest displayable outgoing item of a room (hot, `outgoing_room`).
    /// Per summarised room.
    /// Binds the room.
    /// Messages, media, stickers, polls and locations outside threads, but no cancelled item kept as a notice
    /// (phase 8, `withdrawn`).
    static let latest: some StoreQuery<RoomNid, OutgoingLatestRow> = SyncModule.query(
        """
        WITH newest AS (
            SELECT * FROM outgoing
            WHERE room_nid = ? AND kind IN (1, 2, 6, 7, 10) AND thread_root_nid IS NULL AND phase <> 8
            ORDER BY created_commit DESC, lane_seq DESC LIMIT 1
        )
        SELECT txn_id, kind, content, (
            SELECT e.txn_id FROM outgoing AS e
            WHERE newest.kind = 1 AND e.room_nid = newest.room_nid AND e.kind = 4
              AND (e.target_txn = newest.txn_id OR e.target_event_nid = newest.event_nid)
            ORDER BY e.created_commit DESC, e.lane_seq DESC LIMIT 1
        ) FROM newest
        """
    )

    /// Outgoing items a commit created in a room (hot, `outgoing_room`).
    /// Per summarised room.
    /// Binds the room and the pending commit.
    static let createdInCommit: some StoreQuery<Parameters<RoomNid, CommitSeq>, Int64> = SyncModule.query(
        "SELECT count(*) FROM outgoing WHERE room_nid = ? AND created_commit = ?"
    )

    /// The sealed content of one outgoing item (hot).
    /// Per queued edit.
    /// Binds the transaction ID.
    static let contentByTransaction: some StoreQuery<String, SealedContentRow> = SyncModule.query(
        "SELECT content FROM outgoing WHERE txn_id = ?"
    )
}

/// The newest displayable outgoing item.
struct OutgoingLatestRow: Sendable, SQLRowDecodable {
    /// The item.
    let transaction: TransactionId
    /// What it sends.
    let kind: OutgoingKind
    /// Its sealed plaintext content.
    let content: SealedBlob
    /// The most recent correction, both before and after the server assigns the original its ID.
    let pendingEdit: TransactionId?

    /// Decodes the item and the transaction of its latest edit.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let transaction = try RelationColumns.optionalTransaction(row, 0) else {
            throw row.failure(0, .missingColumn)
        }
        self.transaction = transaction
        kind = try row.code(OutgoingKind.self, 1)
        content = SealedBlob(bytes: try row.blob(2))
        pendingEdit = try RelationColumns.optionalTransaction(row, 3)
    }
}

/// One sealed content column.
struct SealedContentRow: Sendable, SQLRowDecodable {
    /// The sealed bytes.
    let content: SealedBlob

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        content = SealedBlob(bytes: try row.blob(0))
    }
}

/// The phase codes of `outgoing.phase`, in the declaration order of DC 12.3's `OutgoingPhase`; the send
/// pipeline (W7.1) writes these codes and the summary reads them for `send_queue`.
package enum OutgoingPhaseCode: Int64, PersistedCode, CaseIterable {
    /// Waiting for its turn.
    case queued = 1
    /// Waiting for a prerequisite.
    case waiting = 2
    /// Uploading media.
    case uploading = 3
    /// Encrypted or frozen; request in flight.
    case sending = 4
    /// Sent; awaiting placement.
    case sent = 5
    /// Needs the user.
    case blocked = 6
    /// Definitive failure.
    case failed = 7
    /// Cancelled after a file reached the server; kept as the window's notice until dismissed.
    case withdrawn = 8
}
