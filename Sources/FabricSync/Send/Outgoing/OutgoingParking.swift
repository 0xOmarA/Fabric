package import FabricCore
package import FabricStore
internal import FabricWork

/// Why a room's own latest outgoing message waits, read in a list's snapshot, so the room's row says it waits as its
/// transcript does (DESIGN §3.12.2, C-244).
nonisolated package enum OutgoingListWait: Sendable, Hashable {
    /// Parked only for the account's suspension: "Waiting · Account suspended", with no failure mark.
    case suspended
    /// Waiting its turn behind a message of the room that was not sent, which the person must send or delete first.
    case behindNotSent
}

/// Reads why a room's latest outgoing message waits (`OutgoingListWait`).
nonisolated package enum OutgoingParking {
    /// Why `transaction` in `room` waits, if it waits for a suspension or behind a message not sent; the room's stored
    /// items are marked in queue order as the transcript marks them (`OutgoingItem.markingWaitsBehindNotSent`).
    package static func wait(
        of transaction: TransactionId, in room: RoomId, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> OutgoingListWait? {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        let items = try snapshot.query(OutgoingRoomQuery.ofRoom, nid).map { row throws(StoreFailure) in try OutgoingItem(row: row, in: snapshot) }
        guard let item = OutgoingItem.markingWaitsBehindNotSent(items).first(where: { $0.transaction == transaction }) else {
            return nil
        }
        switch item.queue {
        case .parked(.accountRestricted): return .suspended
        case .behindNotSent: return .behindNotSent
        default: return nil
        }
    }
}
