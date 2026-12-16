package import FabricCore
package import FabricStore

/// Work owned by other modules during account compaction. Every step shares the job's transaction.
/// Only an explicit Forget removes messages. A storage budget applies to notification history alone.
package protocol CompactionServices: Sendable {
    /// Retain the local event ID while a notification still refers to it.
    func references(_ event: EventNid, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool

    /// Delete related records after the event rows, while their IDs are still available.
    func eventsForgotten(_ events: [EventNid], room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure)

    /// Remove up to `limit` more records for the forgotten room, including those with no event row.
    func forgetRoomRows(_ room: RoomId, roomNid: RoomNid, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int

    /// Trim notification records and suppressed rings, returning the number removed.
    func trimHistory(budget: StoreBytes, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int

    /// Perform one bounded search index merge and report whether it wrote anything.
    func mergeSearchIndex(in txn: inout WriteTransaction) throws(StoreFailure) -> Bool
}
