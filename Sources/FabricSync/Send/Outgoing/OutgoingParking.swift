package import FabricCore
package import FabricStore
internal import FabricWork

/// Whether a room's own latest outgoing message waits only because the account is suspended, read in a list's
/// snapshot, so the room's row can say "Waiting · Account suspended" as its transcript does (DESIGN §3.12.2, C-244).
nonisolated package enum OutgoingParking {
    /// Whether `transaction` in `room` is parked for the account's restriction.
    package static func waitsForSuspension(
        _ transaction: TransactionId, in room: RoomId, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return false
        }
        for row in try snapshot.query(OutgoingRoomQuery.ofRoom, nid) {
            let item = try OutgoingItem(row: row, in: snapshot)
            if item.transaction == transaction {
                return item.queue == .parked(.accountRestricted)
            }
        }
        return false
    }
}
