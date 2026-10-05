package import FabricStore

/// Why a room is degraded: the anomalies of DC 6.9, persisted in `room_health.reason`.
///
/// Each anomaly has one detector and one remedy, the per-room repair (`sync.repairRoom`), so no symptom needs
/// code of its own (C23): repair replaces the room's state from an authoritative snapshot and recomputes every
/// projection.
///
/// ```swift
/// try anomalies.report(.encryptionDowngrade, room: room, trace: trace, in: &txn)
/// ```
package enum RoomAnomaly: Int64, PersistedCode, CaseIterable {
    /// A room savepoint rolled back during a sync segment (backbone 2.7); detected at ingest.
    case quarantined = 1
    /// A joined room with full state coverage holds no `m.room.create`; detected at the per-room stage.
    case missingCreate = 2
    /// A section contradicts the stored own membership with no own member event in the batch; detected at
    /// ingest (DC 9.1).
    case ownMembershipMismatch = 3
    /// Member coverage is complete but the server's joined-count hint differs from the local count for three
    /// consecutive batches that touched the room; detected at the per-room stage.
    case memberCountMismatch = 4
    /// The room's `m.room.encryption` was redacted or replaced by invalid content (`room_encryption.downgrade`);
    /// detected at ingest (DC 9.4).
    case encryptionDowngrade = 5
    /// A projection's stored rows differ from its rebuild from primary data; detected by the production audit
    /// (DC 4.1).
    case projectionMismatch = 6
    /// The user asked for the room to be repaired; command import.
    case userRequested = 7
}
