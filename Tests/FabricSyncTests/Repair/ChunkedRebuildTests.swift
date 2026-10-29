import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 6.9 `rebuild` "chunked under 50 ms": the chunked rebuilds of the relations index and the summary write
/// exactly the rows of their whole-room rebuild. Every chunk runs with a spent budget, so it stops at its
/// first batch boundary, and its cursor passes through JSON between transactions as the repair's payload does.
/// Weaker oracle: the reference is Fabric's own whole-room rebuild and audit digest.
@Suite(.scratchDirectory)
struct ChunkedRebuildTests {
    /// After the random relation-heavy commits of the incremental suite, every output row of the relations index
    /// is deleted; rebuilding each room in chunks restores the digests of a whole-room rebuild, and the audit
    /// finds nothing.
    @Test(arguments: Array(UInt64(1)...UInt64(4)))
    func chunkedRelationsRebuildFromNothingEqualsWholeRoomRebuild(seed: UInt64) async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        var scenario = RelationsScenario(seed: seed)
        for _ in 0..<100 {
            try await scenario.step(fixture)
        }
        try await scenario.rebuildAll(fixture)
        let whole = try await scenario.storedDigests(fixture)
        try await ChunkedRebuilds.wipeRelations(fixture.writer)
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        var chunks: [Int] = []
        for room in scenario.rooms {
            chunks.append(try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer))
        }
        let chunked = try await scenario.storedDigests(fixture)
        let audit = try await fixture.audit(scenario.rooms)

        // Assert
        #expect(chunked == whole)
        #expect(audit.mismatches == [])
        #expect(chunks.allSatisfy { $0 == 3 }, "\(chunks)")
    }

    /// A stray replacement row is the damage a repair exists to fix: a valid `m.replace` row of the room whose
    /// relating event is not stored in the room, later than the real edit. The chunked rebuild deletes it before
    /// effective content reads replacements, so the original keeps its real edit and edit count, as the
    /// whole-room rebuild computes them, and the audit finds nothing.
    @Test func chunkedRelationsRebuildWithAStrayReplacementRowEqualsWholeRoomRebuild() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("stray")
        try await fixture.store(
            [.message("stray-original", "first", timestamp: 100), .edit("stray-edit", of: "stray-original", "second", timestamp: 200)],
            in: room)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.strayReplacement(of: EventID.make("stray-original"), in: room, storedUnder: room, txn: &txn)
        }
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer)
        let effective = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("stray-original"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(chunks == 3)
        #expect(effective.edit == .edited(by: EventID.make("stray-edit")))
        #expect(effective.editCount == 1)
        #expect(audit.mismatches == [])
    }

    /// A valid replacement row stored under another room, naming an original of the room being rebuilt, is
    /// stale until that other room is repaired; the whole-room rebuild never counts it, since it groups only the
    /// room's own rows. Rebuilding only the original's room in chunks keeps the real edit and edit count, and the
    /// audit of the room finds nothing.
    @Test func chunkedRelationsRebuildIgnoresAStaleReplacementRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("staleTarget")
        let elsewhere = RoomID.make("staleElsewhere")
        try await fixture.store(
            [.message("stale-original", "first", timestamp: 100), .edit("stale-edit", of: "stale-original", "second", timestamp: 200)],
            in: room)
        try await fixture.store([.message("stale-neighbour", "hi", timestamp: 100)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.strayReplacement(of: EventID.make("stale-original"), in: room, storedUnder: elsewhere, txn: &txn)
        }
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer)
        let effective = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("stale-original"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(chunks == 3)
        #expect(effective.edit == .edited(by: EventID.make("stale-edit")))
        #expect(effective.editCount == 1)
        #expect(audit.mismatches == [])
    }

    /// Aggregates whose values are right but whose stored home is another room (written before the target's
    /// event was stored in its room) are rewritten under the target's room by the chunked rebuild of that room:
    /// the values alone compare equal, so only the home check finds them. Afterwards the aggregate's one home is
    /// the room and the audit of both rooms finds nothing.
    @Test func chunkedRelationsRebuildMovesEqualAggregatesStoredUnderAStaleHome() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("homeTarget")
        let elsewhere = RoomID.make("homeElsewhere")
        try await fixture.store(
            [.message("home-original", "first", timestamp: 100), .reaction("home-reaction", to: "home-original", key: "👍", sender: RelationsFixture.bob)],
            in: room)
        try await fixture.store([.message("home-neighbour", "hi", timestamp: 100)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.moveAggregates(of: EventID.make("home-original"), to: elsewhere, txn: &txn)
        }
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer)
        let homes = try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(AggregateHomes.of, EventID.make("home-original").rawValue)
        }
        let reactions = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("home-original"), in: snapshot)
        }
        let audit = try await fixture.audit([room, elsewhere])

        // Assert
        #expect(chunks == 3)
        #expect(homes == [room.rawValue])
        #expect(reactions == [ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none)])
        #expect(audit.mismatches == [])
    }

    /// A valid annotation row stored under another room, naming a target of the room being rebuilt, is stale
    /// until that other room is repaired (a valid annotation lies in its target's home); the whole-room rebuild
    /// never counts it, since it groups only the room's own rows. The chunked rebuild of the target's room counts
    /// only the real reaction and names the group by its key, and the audit of the room finds nothing.
    @Test func chunkedRelationsRebuildIgnoresAStaleAnnotationRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("staleAnnotationTarget")
        let elsewhere = RoomID.make("staleAnnotationElsewhere")
        try await fixture.store([.message("stale-annotation-target", "first", timestamp: 100)], in: room)
        try await fixture.store(
            [.reaction("stale-annotation", to: "stale-annotation-target", key: "👍\u{FE0F}", sender: RelationsFixture.carol)], in: elsewhere)
        try await fixture.store(
            [.reaction("stale-annotation-real", to: "stale-annotation-target", key: "👍", sender: RelationsFixture.bob)], in: room)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.revalidate(EventID.make("stale-annotation"), txn: &txn)
        }
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer)
        let reactions = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("stale-annotation-target"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(chunks == 3)
        #expect(reactions == [ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none)])
        #expect(audit.mismatches == [])
    }

    /// A valid thread-reply row stored under another room, naming a root of the room being rebuilt, is stale
    /// until that other room is repaired (a valid reply lies in its root's home); the whole-room rebuild never
    /// counts it. The chunked rebuild of the root's room summarises only the real reply, and the audit of the
    /// room finds nothing.
    @Test func chunkedRelationsRebuildIgnoresAStaleThreadReplyRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("staleReplyRoot")
        let elsewhere = RoomID.make("staleReplyElsewhere")
        try await fixture.store(
            [.message("stale-reply-root", "topic", timestamp: 100), .threadReply("stale-reply-real", root: "stale-reply-root", "a", timestamp: 200)],
            in: room)
        try await fixture.store(
            [.threadReply("stale-reply", root: "stale-reply-root", "b", sender: RelationsFixture.carol, timestamp: 300)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.revalidate(EventID.make("stale-reply"), txn: &txn)
        }
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: room, writer: fixture.writer)
        let summary = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("stale-reply-root"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(chunks == 3)
        #expect(summary.replies == .exact(1))
        #expect(summary.latest == EventID.make("stale-reply-real"))
        #expect(audit.mismatches == [])
    }

    /// A room of 763 stored events of four types (create, 751 member events, name, ten messages) is rebuilt in
    /// nine chunks: four batches of relation rows, four of effective content (each resuming after the last
    /// event's type and integer), and the tail; afterwards the audit finds the relations index equal to a
    /// whole-room rebuild.
    @Test func chunkedRelationsRebuildOfLargeRoomResumesInsidePhasesAndEqualsWholeRoomRebuild() async throws {
        // Arrange
        let room = try await SnapshotChunkRoom.make(members: 700)
        _ = try await room.projectionSteps(applying: SnapshotChunkRoom.chunk(room.room))
        let index = try #require(room.projections.compactMap { $0 as? RelationsIndex }.first)
        let roomId = room.room.room

        // Act
        let chunks = try await ChunkedRebuilds.run(index, room: roomId, writer: room.fixture.writer)
        let audit = try await ProjectionAudit(registry: try ProjectionRegistry(room.projections), readers: room.fixture.readers)
            .audit([.room(roomId)])

        // Assert
        #expect(chunks == 9)
        #expect(audit.mismatches == [])
    }

    /// A room of 751 members (700, then a chunk of 51 in which two share a name) whose stored names are damaged
    /// (one deleted, one wrong, one left for a user who is no member) is rebuilt in four chunks of one batch of
    /// up to 250 members each: every name equals the whole-room rebuild's, the stray name is gone, and the audit
    /// finds nothing.
    @Test func chunkedSummaryRebuildOfDamagedNamesEqualsWholeRoomRebuild() async throws {
        // Arrange
        let room = try await SnapshotChunkRoom.make(members: 700)
        _ = try await room.projectionSteps(applying: SnapshotChunkRoom.chunk(room.room))
        let summary = try #require(room.projections.compactMap { $0 as? RoomSummary }.first)
        let roomId = room.room.room
        try await room.fixture.write { txn throws(StoreFailure) in try ChunkedRebuilds.damageNames(of: roomId, in: &txn) }

        // Act
        let chunks = try await ChunkedRebuilds.run(summary, room: roomId, writer: room.fixture.writer)
        let audit = try await room.summaryAudit()
        let names = try await room.fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(ChunkedRebuildNames.of, Parameters(roomId.rawValue, "@twin:server.example", "@ghost:server.example"))
        }

        // Assert
        #expect(chunks == 4)
        #expect(audit.isEmpty, "\(audit)")
        #expect(names == ["User 200 (@twin:server.example)"])
    }
}

/// Drives chunked rebuilds the way `sync.repairRoom` does and damages stored rows for them.
enum ChunkedRebuilds {
    /// A user who is no member of the damaged room.
    static let ghost = try! UserId("@ghost:server.example")
    /// The member whose stored name is replaced.
    static let renamed = try! UserId("@u2:server.example")
    /// The member whose stored name is deleted.
    static let removed = try! UserId("@u1:server.example")

    /// Rebuilds `room` for `projection` one chunk per transaction with a budget of one key, which every batch spends,
    /// passing the cursor through JSON between chunks; returns the number of chunks.
    static func run<Chunked: ChunkedRoomRebuild>(_ projection: Chunked, room: RoomId, writer: FencedWriter) async throws -> Int {
        let budget = try RoomRebuildBudget(keys: 1)
        var position = RoomRebuildPosition<Chunked.RebuildCursor>.start
        var chunks = 0
        while true {
            let from = position
            let result = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
                try projection.rebuildChunk(of: room, from: from, within: budget, in: &txn)
            }
            chunks += 1
            switch result {
            case .finished:
                return chunks
            case .more(let cursor):
                position = .resume(try Chunked.RebuildCursor(json: try JSONDocument.parse(cursor.jsonValue().encoded()).root))
            }
        }
    }

    /// Deletes every output row of the relations index.
    static func wipeRelations(_ writer: FencedWriter) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            for table in RelationOutputsWipe.allCases {
                try txn.execute(table, NoBindings(), effect: .bookkeeping)
            }
        }
    }

    /// Writes a valid replacement row stored under `rowRoom` naming `original` of `room`, later than any real
    /// edit, whose relating event is interned in `rowRoom` but not stored there; `rowRoom` is `room` for a stray
    /// of the room itself, another room for a stale row that room's repair has not reached yet.
    static func strayReplacement(of original: EventId, in room: RoomId, storedUnder rowRoom: RoomId, txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let roomNid = try txn.intern(room)
        let rowRoomNid = try txn.intern(rowRoom)
        let stray = try txn.intern(EventID.make("stray-unstored"), receivedIn: rowRoomNid)
        let target = try txn.intern(original, receivedIn: roomNid)
        let sender = try txn.intern(RelationsFixture.bob)
        try txn.execute(StrayRelationInsert.replacement, Parameters(stray.nid, rowRoomNid, target.nid, sender), effect: .bookkeeping)
    }

    /// Marks the stored relation row of `relating` valid behind the relations index's back, as a row of another
    /// room still says valid before that room's rows are recomputed.
    static func revalidate(_ relating: EventId, txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let reference) = try txn.lookup(relating) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relating event \(relating) is not interned"))
        }
        try txn.execute(RelationRevalidate.row, reference.nid, effect: .bookkeeping)
    }

    /// Rewrites the stored home of every aggregate of `target` to `room`, leaving its values as they are.
    static func moveAggregates(of target: EventId, to room: RoomId, txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        guard case .interned(let reference) = try txn.lookup(target) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "aggregate target \(target) is not interned"))
        }
        try txn.execute(AggregateHomeMove.ofTarget, Parameters(reference.nid, roomNid), effect: .bookkeeping)
    }

    /// Deletes the name of `@u1`, renames `@u2` and stores a name for `@ghost`, who is no member of the room.
    static func damageNames(of room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        let ghost = try txn.intern(Self.ghost)
        let renamed = try txn.intern(Self.renamed)
        let removed = try txn.intern(Self.removed)
        try txn.execute(MemberNameDelete.one, Parameters(roomNid, removed), effect: .bookkeeping)
        try txn.execute(MemberNamePut.one, Parameters(roomNid, renamed, "Wrong"), effect: .bookkeeping)
        try txn.execute(MemberNamePut.one, Parameters(roomNid, ghost, "Ghost"), effect: .bookkeeping)
    }
}

/// Deletes of every output table of the relations index.
private enum RelationOutputsWipe: StoreStatement, CaseIterable {
    /// `event_relation`.
    case relations
    /// `event_thread`.
    case assignments
    /// `event_effective`.
    case effective
    /// `reaction_aggregate`.
    case aggregates
    /// `thread_summary`.
    case summaries

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relations: "DELETE FROM event_relation"
        case .assignments: "DELETE FROM event_thread"
        case .effective: "DELETE FROM event_effective"
        case .aggregates: "DELETE FROM reaction_aggregate"
        case .summaries: "DELETE FROM thread_summary"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a valid replacement row behind the relations index's back.
private enum StrayRelationInsert: StoreStatement {
    /// The insert.
    case replacement

    /// Relating event, room, original, sender.
    typealias Bindings = Parameters<EventNid, RoomNid, EventNid, UserNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_relation (relating_nid, room_nid, target_nid, rel_type, raw_rel_type, sender_nid, key, key_norm,
                                    validity, validity_reason, order_ts)
        VALUES (?1, ?2, ?3, 1, 'm.replace', ?4, NULL, NULL, 1, NULL, 9999)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Marks one relation row valid behind the relations index's back.
private enum RelationRevalidate: StoreStatement {
    /// The update.
    case row

    /// The relating event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "UPDATE event_relation SET validity = 1, validity_reason = NULL WHERE relating_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Rewrites the home of a target's aggregates behind the relations index's back.
private enum AggregateHomeMove: StoreStatement {
    /// The update.
    case ofTarget

    /// Target and the new home.
    typealias Bindings = Parameters<EventNid, RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE reaction_aggregate SET room_nid = ?2 WHERE target_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The rooms a target's aggregates are stored under, by event ID.
enum AggregateHomes: StoreQuery {
    /// The rooms.
    case of

    /// The target's event ID.
    typealias Bindings = String
    /// One room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT DISTINCT r.room_id FROM reaction_aggregate AS a JOIN room_ref AS r ON r.room_nid = a.room_nid
        JOIN event_ref AS f ON f.event_nid = a.target_nid WHERE f.event_id = ? ORDER BY r.room_id
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes one stored name behind the summary's back.
private enum MemberNameDelete: StoreStatement {
    /// The delete.
    case one

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM member_display WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one stored name behind the summary's back.
private enum MemberNamePut: StoreStatement {
    /// The write.
    case one

    /// Room, user and name.
    typealias Bindings = Parameters<RoomNid, UserNid, String>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO member_display (room_nid, user_nid, name) VALUES (?1, ?2, ?3)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored names of two users of one room, by room ID.
private enum ChunkedRebuildNames: StoreQuery {
    /// The names.
    case of

    /// Room ID and two user IDs.
    typealias Bindings = Parameters<String, String, String>
    /// One name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.name FROM member_display AS d JOIN room_ref AS r ON r.room_nid = d.room_nid
        JOIN user_ref AS u ON u.user_nid = d.user_nid WHERE r.room_id = ?1 AND u.user_id IN (?2, ?3) ORDER BY u.user_id
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
