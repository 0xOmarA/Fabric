package import FabricStore
package import FabricWork

/// Writes again the room-list entries a migration named in `room_list_rekey` (DC 2.6, 10.5): sync version 3 gave
/// every stored sort key the new layout with "no order" in one SQL step, so the list never mixes layouts, and this
/// job then puts each favourite, low-priority and server-notice room at its tag's `order` and indexes its user tags,
/// a bounded chunk of rooms per transaction after the first frame.
///
/// Each chunk rewrites the next rooms through `RoomListOrder.rewrite(_:in:)`, the projection's own formulas, and
/// deletes their names in the same transaction, so a kill between chunks resumes with the rooms left and a room
/// rewritten twice ends with the same rows. A store created by this build has nothing to rekey. Any owner may drain
/// it, as a data migration (the agent may be the only owner for a long time).
///
/// ```swift
/// var jobs = DeferredJobRegistry()
/// try jobs.register(RoomListRekeyJob())
/// ```
package struct RoomListRekeyJob: DeferredJob {
    /// The rooms of the chunk.
    package typealias Plan = [RoomNid]
    /// The same rooms; the work happens in the transaction.
    package typealias Output = [RoomNid]

    /// `sync.roomListRekey`.
    package static let name = JobName("sync.roomListRekey")
    /// Either role.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// With data migrations: the list's order waits for it.
    package static let priority = JobPriority.urgent
    /// Rooms per chunk: each rewrite is a few point reads and writes, far inside the 50 ms chunk budget.
    static let roomsPerChunk = 200

    /// The job.
    package init() {}

    /// The next rooms to rewrite.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[RoomNid]> {
        let rooms = try snapshot.query(RekeyRoomsQuery.next, Int64(Self.roomsPerChunk))
        return rooms.isEmpty ? .drained : .chunk(rooms)
    }

    /// Nothing happens off the writer.
    package func compute(_ plan: [RoomNid]) async throws(JobFailure) -> [RoomNid] {
        plan
    }

    /// Rewrites each room still named and removes its name.
    package func commit(_ output: [RoomNid], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var processed = 0
        for room in output where try txn.query(RekeyRoomQuery.named, room).first != nil {
            try RoomListOrder.rewrite(room, in: &txn)
            try txn.execute(RekeyRoomDelete.named, room, effect: .bookkeeping)
            processed += 1
        }
        return processed == 0 ? .discardedStale : .progressed(processed: processed)
    }
}

/// The next rooms to rewrite, in room order.
enum RekeyRoomsQuery: StoreQuery {
    /// The first rooms.
    case next

    /// The limit.
    typealias Bindings = Int64
    /// One room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM room_list_rekey ORDER BY room_nid LIMIT ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a room is still named.
enum RekeyRoomQuery: StoreQuery {
    /// One room.
    case named

    /// The room.
    typealias Bindings = RoomNid
    /// The room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM room_list_rekey WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes a rewritten room's name.
enum RekeyRoomDelete: StoreStatement {
    /// One room.
    case named

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_list_rekey WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
