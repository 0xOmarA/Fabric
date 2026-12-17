package import FabricStore

/// The two figures shown by Settings. Unused pages don't contribute to live storage.
/// Only rooms known to be encrypted contribute to the raw event byte count.
package struct StorageReport: Sendable, Equatable {
    package let usedBytes: Int64
    package let encryptedBytes: Int64

    package init(usedBytes: Int64, encryptedBytes: Int64) {
        self.usedBytes = usedBytes
        self.encryptedBytes = encryptedBytes
    }

    package static func measure(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StorageReport {
        let space = try StoreSpace.measure(in: snapshot)
        let encrypted = try snapshot.query(encryptedEventBytes, RoomEncryptionState.encrypted).first ?? 0
        return StorageReport(usedBytes: space.live, encryptedBytes: max(encrypted, 0))
    }
}

// A single pass in event order avoids a random table lookup per encrypted event.
private let encryptedEventBytes: some StoreQuery<RoomEncryptionState, Int64> = SyncModule.query(
    """
    SELECT coalesce(sum(e.raw_size) FILTER (WHERE r.state = ?1), 0)
    FROM event AS e LEFT JOIN room_encryption AS r ON r.room_nid = e.room_nid
    """
)
