import FabricStore
import FabricWork

/// Counts live `sync.verifyOwnMembership` intents.
let verificationIntentsQuery: some StoreQuery<NoBindings, Int64> = WorkModule.query(
    "SELECT COUNT(*) FROM intent WHERE kind = 'sync.verifyOwnMembership' AND state IN (1, 2, 3)"
)

/// Thread items in order, by root event ID. Each item is an event ID or `gap:<id>`.
let threadItemsProbe: some StoreQuery<String, String> = SyncModule.query(
    """
    SELECT COALESCE(er.event_id, 'gap:' || t.gap_id) FROM thread_item AS t
    LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
    WHERE t.root_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)
    ORDER BY t.order_key
    """
)

/// Creates a main sequence if absent. Its ID is the room's integer.
let insertMainSequence: some StoreStatement<RoomNid> = SyncModule.statement(
    "INSERT OR IGNORE INTO timeline_sequence (sequence_id, room_nid, role, membership_epoch, created_commit) VALUES (?1, ?1, 1, 1, 1)"
)

/// Thread gap row IDs, oldest first.
let threadGapRows: some StoreQuery<NoBindings, Int64> = SyncModule.query("SELECT gap_id FROM thread_gap ORDER BY gap_id")

/// Records the person's presence choice as the sync outbox does.
let presenceChoiceWrite: some StoreStatement<Parameters<OwnPresence>> = SyncModule.statement(
    "INSERT INTO presence_outbox (id, desired, revision, sent_revision) VALUES (1, ?1, 1, NULL)"
)
