internal import FabricCore
package import FabricStore
package import FabricWork

/// Gives the stored members of the rooms a migration named in `member_name_refold` their look-alike key and their
/// names again (sync version 12, hostile-input A8): `room_member.name_fold` holds `DisplayNames.key` of each display
/// name, which SQL cannot compute, so the migration names every room with members or a pending invitation and this job,
/// after the first frame, writes the keys of one room's members, then the room's names (`MemberDisplay.rebuild`), and
/// marks the room's state so its summary is computed again by today's rules (an invitation's title and picture, a title
/// built from member names), a bounded number of rooms per chunk.
///
/// A kill between chunks resumes with the rooms left, and a room done twice ends with the same rows. Until a room is
/// done, its names follow the comparison of the build that wrote them. A store created by this build has nothing to
/// refold. Any owner may drain it, as a data migration.
///
/// ```swift
/// var jobs = DeferredJobRegistry()
/// try jobs.register(MemberNameRefoldJob())
/// ```
package struct MemberNameRefoldJob: DeferredJob {
    /// The rooms of the chunk.
    package typealias Plan = [RoomNid]
    /// The same rooms; the work happens in the transaction.
    package typealias Output = [RoomNid]

    /// `sync.memberNameRefold`.
    package static let name = JobName("sync.memberNameRefold")
    /// Either role.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// With data migrations: whether two names look alike waits for it.
    package static let priority = JobPriority.urgent
    /// Rooms per chunk: most rooms hold a handful of members.
    static let roomsPerChunk = 20

    /// The job.
    package init() {}

    /// The next rooms to refold.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[RoomNid]> {
        let rooms = try snapshot.query(RefoldRoomsQuery.next, Int64(Self.roomsPerChunk))
        return rooms.isEmpty ? .drained : .chunk(rooms)
    }

    /// Nothing happens off the writer.
    package func compute(_ plan: [RoomNid]) async throws(JobFailure) -> [RoomNid] {
        plan
    }

    /// Writes each room's keys and names while it is still named, and removes its name.
    package func commit(_ output: [RoomNid], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var processed = 0
        for room in output where try txn.query(RefoldRoomQuery.named, room).first != nil {
            let roomId = try Self.refold(room, in: &txn)
            // Marking the room's state recomputes its summary in this transaction (`RoomSummary`): its title from the
            // new names, and an invitation's title and picture by today's rules.
            try txn.execute(RefoldRoomDelete.named, room, effect: roomId.map { .changes([.roomState: [.room($0)]]) } ?? .bookkeeping)
            processed += 1
        }
        return processed == 0 ? .discardedStale : .progressed(processed: processed)
    }

    /// Writes the look-alike key of every member of `room` and the room's names; returns the room's ID, nil when the
    /// store no longer knows it.
    static func refold(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) -> RoomId? {
        for member in try txn.query(RoomMemberNamesQuery.ofRoom, room) {
            try txn.execute(MemberFoldWrite.byUser, Parameters(room, member.user, member.displayName.flatMap(MemberNameKey.of)?.text), effect: .bookkeeping)
        }
        guard case .interned(let roomId) = try txn.identifier(of: room) else {
            return nil
        }
        try MemberDisplay.rebuild(room: room, scopes: [.room(roomId)], in: &txn)
        return roomId
    }
}

/// The next rooms to refold, in room order.
enum RefoldRoomsQuery: StoreQuery {
    /// The first rooms.
    case next

    /// The limit.
    typealias Bindings = Int64
    /// One room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM member_name_refold ORDER BY room_nid LIMIT ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a room is still named.
enum RefoldRoomQuery: StoreQuery {
    /// One room.
    case named

    /// The room.
    typealias Bindings = RoomNid
    /// The room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM member_name_refold WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes a refolded room's name.
enum RefoldRoomDelete: StoreStatement {
    /// One room.
    case named

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM member_name_refold WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one member's look-alike key.
enum MemberFoldWrite: StoreStatement {
    /// By room and user.
    case byUser

    /// The room, the member and the key (none for a name with nothing visible in it).
    typealias Bindings = Parameters<RoomNid, UserNid, String?>

    /// The SQL.
    var sql: StaticString { "UPDATE room_member SET name_fold = ?3 WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
