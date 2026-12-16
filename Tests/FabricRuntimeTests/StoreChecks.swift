import FabricE2EE
import FabricStore
import FabricWork

/// The account's own membership code, by room ID.
let storedMembershipQuery: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
)

/// The intent IDs recorded for a given intent kind.
let intentIDsByKind: some StoreQuery<String, [UInt8]> = WorkModule.query("SELECT intent_id FROM intent WHERE kind = ?")

/// Counts pending and parked intents of this kind, plus those awaiting observation.
let liveIntentCountByKind: some StoreQuery<String, Int64> = WorkModule.query(
    "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2, 3)"
)

/// Counts pending and parked intents of all kinds, plus those awaiting observation.
let allLiveIntentCount: some StoreQuery<NoBindings, Int64> = WorkModule.query("SELECT count(*) FROM intent WHERE state IN (1, 2, 3)")

/// Counts the backup's held copies.
let heldCopyCount: some StoreQuery<NoBindings, Int64> = E2EEModule.query("SELECT count(*) FROM backup_held_copy")

/// Removes the intents queued by setup so a test sees only its own work.
let clearSetupIntents: some StoreStatement<NoBindings> = WorkModule.statement("DELETE FROM intent")

/// Counts pending intents and intents awaiting observation, excluding parked work.
let unparkedIntentCountByKind: some StoreQuery<String, Int64> = WorkModule.query(
    "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2)"
)
