import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 17's `unread.apply40Rooms` as counted work (DC 11.4, attack R1-P5; docs/TESTING.md rule 4): a sync batch that
/// places one new message in each of 40 rooms costs the counts the same SQLite steps whatever the rooms' unread runs
/// hold, and other users' receipts cost them nothing.
///
/// Each room is joined and takes one limited batch (a gap, then its first message, so the main row has the `gap` flag
/// the rows of a catch-up have); copies of that message are then placed after it, one statement per table
/// (`UnreadWorkStore`). The first room's counts are rebuilt from primary data and, the rooms being alike but for their
/// gap, copied to the others with each room's own gap; the first and the last room are audited against a rebuild after
/// the pass. A weaker oracle for the bytes of the events and the seeded rows, exact for the work of the pass, and it
/// keeps the classification of 80,000 events out of a unit test. The measured pass runs as the batch applier runs it
/// (DC 4.1): one transaction that merges each room's batch and runs the per-event and per-room projections inside the
/// room's savepoint.
@Suite(.scratchDirectory)
struct UnreadApplyWorkTests {
    /// The new message's batch costs the projections exactly the same steps at 110, 1,100 and 11,000 unread messages
    /// per room: each main row takes the message as a delta and nothing walks the unread run, under the cap or over it.
    /// The counts stay what a rebuild computes: one more under the cap, the cap's lower bound over it, the gap named.
    @Test func newMessageInFortyRoomsCostsTheSameStepsAtAHundredTenElevenHundredAndElevenThousandUnread() async throws {
        // Arrange
        let sizes = [110, 1_100, 11_000]
        var steps: [Int: Int64] = [:]
        var counts: [Int: [ScopeCounts]] = [:]
        var audits: [Int: [Bool]] = [:]

        // Act
        for size in sizes {
            let store = try await UnreadWorkStore.seed(unreadPerRoom: size)
            steps[size] = try await store.newMessageSteps()
            counts[size] = try await store.mainCounts()
            audits[size] = try await store.audits()
        }

        // Assert
        #expect(steps[1_100] == steps[110], "\(steps)")
        #expect(steps[11_000] == steps[110], "\(steps)")
        #expect(counts[110]?.map(\.unread.value) == Array(repeating: 111, count: UnreadWorkStore.rooms))
        #expect(counts[1_100]?.map(\.unread.value) == Array(repeating: 1_000, count: UnreadWorkStore.rooms))
        #expect(counts[11_000]?.map(\.unread.value) == Array(repeating: 1_000, count: UnreadWorkStore.rooms))
        #expect(sizes.allSatisfy { counts[$0]?.allSatisfy(\.unread.namesAGap) == true })
        #expect(sizes.allSatisfy { audits[$0] == [true, true] }, "\(audits)")
    }

    /// Five other users' receipts in each of the 40 rooms of 1,100 unread messages, stored in one transaction with the
    /// projections run room by room, run no projection step: other users' receipts are no input of the counts
    /// (`othersReceipts`, DC 11.4), whatever the rooms hold.
    @Test func otherUsersReceiptsInFortyRoomsRunNoProjectionStep() async throws {
        // Arrange
        let store = try await UnreadWorkStore.seed(unreadPerRoom: 1_100)

        // Act
        let steps = try await store.foreignReceiptSteps(perRoom: 5)
        let stored = try await store.fixture.receiptRow(try UnreadWorkStore.room(UnreadWorkStore.rooms - 1), user: try UnreadWorkStore.reader(4))

        // Assert
        #expect(steps == 0)
        #expect(stored.map(\.event) == ["$w39-01099"])
    }
}

extension UnreadCount {
    /// The number, exact or a lower bound.
    fileprivate var value: Int {
        switch self {
        case .exact(let value), .atLeast(let value, _): value
        }
    }

    /// Whether the count is a lower bound that names a gap.
    fileprivate var namesAGap: Bool {
        guard case .atLeast(_, let uncertainty) = self else {
            return false
        }
        return uncertainty.causes.contains { if case .gap = $0 { true } else { false } }
    }
}

/// An `UnreadFixture` store of 40 joined rooms, each with a gap after its read position and `unreadPerRoom` messages
/// from Alice after the gap.
private struct UnreadWorkStore {
    /// Rooms in the batch.
    static let rooms = 40

    /// The store.
    let fixture: UnreadFixture
    /// Messages per room.
    let unreadPerRoom: Int

    /// Room `index`.
    static func room(_ index: Int) throws -> RoomId {
        try RoomId("!work\(index):example.org")
    }

    /// The ID of copy `copy` (from 1) of room `room`'s first message: five digits, so the IDs of a room's copies sort in
    /// the order they are inserted in and every insert appends to `event_ref`'s index.
    static func copy(_ copy: Int, of room: Int) -> String {
        let digits = String(copy)
        return "$w\(room)-" + String(repeating: "0", count: max(0, 5 - digits.count)) + digits
    }

    /// Reader `index`, a user who is not the account.
    static func reader(_ index: Int) throws -> UserId {
        try UserId("@reader\(index):example.org")
    }

    /// Seeds the rooms: each joined, its first message delivered by a limited batch and `unreadPerRoom - 1` copies placed
    /// after it; the first room's counts are rebuilt and copied to the others. The joins and the batches each take one
    /// commit, room by room in the room's savepoint.
    static func seed(unreadPerRoom: Int) async throws -> UnreadWorkStore {
        let fixture = try await UnreadFixture.make()
        let rooms = try (0..<rooms).map(room)
        let joins = try rooms.map { room in try RoomEvents.join(RoomEvents.fullSnapshot(UnreadFixture.baseState(of: room)), in: room) }
        try await fixture.write { txn throws(StoreFailure) in
            for delta in joins {
                try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    _ = try RoomStateIngest(account: UnreadFixture.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
        let firsts = try (0..<Self.rooms).map { try EventId("$w\($0)-0") }
        try await fixture.sync(rooms, firsts: firsts)
        let copies = Int64(unreadPerRoom - 1)
        try await fixture.write { txn throws(StoreFailure) in
            for (index, first) in firsts.enumerated() {
                guard case .interned(let reference) = try txn.lookup(first), let major = try txn.query(WorkKeyQuery.ofEvent, reference.nid).first?.major,
                    (0..<(1 << 56)).contains(major)
                else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "first message of room \(index) not placed at a whole major"))
                }
                let before = try txn.query(WorkLastEventQuery.nid, NoBindings()).first ?? 0
                try txn.execute(WorkReferenceCopies.rows, Parameters(reference.nid, before, copies, "$w\(index)-"), effect: .bookkeeping)
                try txn.execute(WorkEventCopies.rows, Parameters(reference.nid, before, copies), effect: .bookkeeping)
                try txn.execute(WorkItemCopies.rows, Parameters(reference.nid, before, copies, major), effect: .bookkeeping)
            }
        }
        let counts = fixture.counts
        try await fixture.write { txn throws(StoreFailure) in
            try counts.rebuildRoom(rooms[0], in: &txn)
            for room in rooms.dropFirst() {
                guard case .interned(let template) = try txn.lookup(rooms[0]), case .interned(let nid) = try txn.lookup(room) else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "room not interned"))
                }
                try txn.execute(WorkRowCopies.rows, Parameters(template, nid), effect: .bookkeeping)
            }
        }
        return UnreadWorkStore(fixture: fixture, unreadPerRoom: unreadPerRoom)
    }

    /// The projection steps of one sync batch placing one more message from Alice in every room.
    func newMessageSteps() async throws -> Int64 {
        let edges = try UnreadEdges.next(since: unreadPerRoom, limit: 20)
        let batches = try (0..<Self.rooms).map { index in
            try ServerOrderedBatch(
                room: try Self.room(index), events: [UnreadEvent.message("$w\(index)-new").batchEvent], arrival: .liveSync, edges: .sync(edges))
        }
        return try await fixture.write { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                    try ReceiptResolution.resolve(after: outcome, room: batch.room, account: UnreadFixture.me, in: &txn)
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(batch.room))
                }
            }
            return txn.projectionSteps
        }
    }

    /// The projection steps of one transaction storing `perRoom` other users' `m.read` receipts at every room's newest
    /// message, room by room, as a sync batch's receipts are applied.
    func foreignReceiptSteps(perRoom: Int) async throws -> Int64 {
        let receipts = try (0..<Self.rooms).map { index in
            (try Self.room(index), try Self.receipts(at: Self.copy(unreadPerRoom - 1, of: index), readers: perRoom))
        }
        return try await fixture.write { txn throws(StoreFailure) in
            for (room, entries) in receipts {
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    try ReceiptIngest(account: UnreadFixture.me).apply(entries, room: room, in: &txn)
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
                }
            }
            return txn.projectionSteps
        }
    }

    /// Every room's main counts.
    func mainCounts() async throws -> [ScopeCounts] {
        var counts: [ScopeCounts] = []
        for index in 0..<Self.rooms {
            counts.append(try await fixture.mainCounts(try Self.room(index)))
        }
        return counts
    }

    /// Whether the first and the last room's rows equal a rebuild.
    func audits() async throws -> [Bool] {
        [try await fixture.auditMatches(try Self.room(0)), try await fixture.auditMatches(try Self.room(Self.rooms - 1))]
    }

    /// The `m.read` receipts of `readers` readers at `event`, as an `m.receipt` content carries them.
    private static func receipts(at event: String, readers: Int) throws -> [ReceiptEntry] {
        let users = try (0..<readers).map { "\"\(try reader($0).rawValue)\":{\"ts\":1700000000000}" }.joined(separator: ",")
        let json = "{\"\(event)\":{\"m.read\":{\(users)}}}"
        return ReceiptEntry.entries(of: try EventContentView(try JSONDocument.parse(Array(json.utf8)).root)).compactMap { decoded in
            guard case .valid(let entry, _) = decoded else {
                return nil
            }
            return entry
        }
    }
}

extension UnreadFixture {
    /// Delivers each room's first message in a limited batch (a gap before it), all rooms in one commit, each merged
    /// and its receipts resolved inside the room's savepoint.
    fileprivate func sync(_ rooms: [RoomId], firsts: [EventId]) async throws {
        let edges = try UnreadEdges.next(since: 0, limit: 1, limited: .limited, prevBatch: 0)
        let batches = try zip(rooms, firsts).map { room, first in
            try ServerOrderedBatch(room: room, events: [UnreadEvent.message(first.rawValue).batchEvent], arrival: .liveSync, edges: .sync(edges))
        }
        try await write { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                    try ReceiptResolution.resolve(after: outcome, room: batch.room, account: Self.me, in: &txn)
                }
            }
        }
    }
}

/// The major of an event's main-sequence key.
private enum WorkKeyQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The key.
    typealias Row = WorkKeyRow

    /// The SQL.
    var sql: StaticString { "SELECT order_key FROM timeline_item WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A key without a fraction, as its major.
private struct WorkKeyRow: Sendable, SQLRowDecodable {
    /// The major: the key's eight bytes with the sign bit flipped (`OrderKey.bytes`).
    let major: Int64

    /// Decodes `order_key`; a key with a fraction is refused.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let bytes = try row.blob(0)
        guard bytes.count == 8 else {
            throw row.failure(0, .outOfRange)
        }
        major = Int64(bitPattern: bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } ^ (1 << 63))
    }
}

/// The greatest event integer.
private enum WorkLastEventQuery: StoreQuery {
    /// One row.
    case nid

    /// None.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT coalesce(max(event_nid), 0) FROM event_ref" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The `event_ref` rows of a room's copies: copy `i` (1 to `?3`) is event `?2 + i`, named `?4` and `i` in five digits
/// (`UnreadWorkStore.copy`), in the first message's (`?1`) room.
private enum WorkReferenceCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before the first copy's, the copies and the ID prefix.
    typealias Bindings = Parameters<EventNid, Int64, Int64, String>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM copy WHERE i < ?3)
        INSERT INTO event_ref (event_nid, event_id, room_nid)
        SELECT ?2 + copy.i, ?4 || printf('%05d', copy.i), r.room_nid FROM copy, event_ref AS r WHERE r.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The `event` rows of a room's copies: copy `i` (1 to `?3`) is event `?2 + i` with the first message's (`?1`) columns.
private enum WorkEventCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before the first copy's and the copies.
    typealias Bindings = Parameters<EventNid, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM copy WHERE i < ?3)
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by, raw,
                           raw_size, first_arrival, first_commit, timeline_entry)
        SELECT ?2 + copy.i, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.decode, e.redaction, e.redacted_by,
               e.raw, e.raw_size, e.first_arrival, e.first_commit, e.timeline_entry
        FROM copy, event AS e WHERE e.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The main-sequence items of a room's copies: copy `i` (1 to `?3`) is event `?2 + i` at major `?4 + i`, after the first
/// message (`?1`) in its sequence.
private enum WorkItemCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before the first copy's, the copies and the first message's major.
    typealias Bindings = Parameters<EventNid, Int64, Int64, Int64>

    /// The SQL; a major from 0 to 2^56 is stored as `8` and fifteen hex digits once its sign bit is flipped
    /// (`OrderKey.bytes`).
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM copy WHERE i < ?3)
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        SELECT t.sequence_id, unhex('8' || printf('%015X', ?4 + copy.i)), 1, ?2 + copy.i, NULL, NULL, t.inserted_commit
        FROM copy, timeline_item AS t WHERE t.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The count rows of the template room (`?1`) copied to an alike room (`?2`), the main row's oldest gap after the
/// position (`StoredCertainty`, bits 32 to 62) replaced by the room's own one gap.
private enum WorkRowCopies: StoreStatement {
    /// The rows.
    case rows

    /// The template room and the room.
    typealias Bindings = Parameters<RoomNid, RoomNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_unread (room_nid, thread, root_nid, unread, notify, highlight, certainty, marked_unread)
        SELECT ?2, u.thread, u.root_nid, u.unread, u.notify, u.highlight,
               CASE WHEN u.certainty >> 32 = 0 THEN u.certainty ELSE (u.certainty & 4294967295) | (g.gap_id << 32) END, u.marked_unread
        FROM room_unread AS u,
             (SELECT g.gap_id FROM timeline_gap AS g JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id AND s.role = 1
              WHERE s.room_nid = ?2) AS g
        WHERE u.room_nid = ?1
        ON CONFLICT (room_nid, thread, root_nid) DO UPDATE SET
          unread = excluded.unread, notify = excluded.notify, highlight = excluded.highlight, certainty = excluded.certainty,
          marked_unread = excluded.marked_unread
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}
