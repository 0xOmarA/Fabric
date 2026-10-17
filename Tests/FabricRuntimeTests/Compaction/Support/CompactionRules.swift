import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork

/// The rows DC 16's rules read that no production writer of these tests produces, written as their writers would
/// have (the storage-settings and room-opened commands, membership changes, the hierarchy cache), and the reads the
/// rule tests assert on.
extension CompactionStore {
    /// Stores the user's "Keep all encrypted history on this Mac" choice with the default budget, as the
    /// `sync.setStorageSettings` command's import does.
    func setEncryptedHistory(_ retention: EncryptedHistoryRetention) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(TestCompactionStateWrite.settings, retention, effect: .bookkeeping)
        }
    }

    /// Records that the user opened `room` at `milliseconds` on the homeserver's clock, as the `sync.roomOpened`
    /// command's import does.
    func opened(_ room: RoomId, atMilliseconds milliseconds: Int64) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestRoomOpenedWrite.row, Parameters(roomNid, milliseconds), effect: .bookkeeping)
        }
    }

    /// Sets the account's own membership of `room`.
    func setMembership(of room: RoomId, to membership: OwnMembership) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestMembershipWrite.own, Parameters(membership, roomNid), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Stores `pages` cached `/hierarchy` pages of the space `space`, as `SpaceHierarchyCache` does.
    func cacheHierarchy(of space: String, pages: Int) async throws {
        try await write { txn throws(StoreFailure) in
            for page in 0..<pages {
                try txn.execute(TestHierarchyWrite.page, Parameters(space, Int64(page)), effect: .bookkeeping)
            }
        }
    }

    /// The cached hierarchy pages of `space`.
    func hierarchyPages(of space: String) async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(RuleProbe.hierarchyPages, space).first ?? 0 }
    }

    /// Whether the `event` row of `event` is stored.
    func isStored(_ event: EventId) async throws -> Bool {
        try await read { snapshot throws(StoreFailure) in !(try snapshot.query(RuleProbe.eventRow, event.rawValue)).isEmpty }
    }

    /// Places Alice's `m.room.redaction` `id` of `target` at the live end in one sync batch and applies it in the same
    /// transaction, as the sync batch applier's settlement does (DC 8.7), so `target`'s row is stored redacted with
    /// `redacted_by` naming the redaction.
    func redact(_ target: EventId, with id: String, in room: RoomId) async throws {
        let redaction = TestEvent(
            id: id, sender: Self.alice, type: "m.room.redaction", content: #"{"redacts":"\#(target.rawValue)"}"#, timestamp: 1_700_000_900_000)
        let edges = SyncTimelineEdges(
            limited: .notLimited, prevBatch: try PaginationToken("\(id)-p"), requestedLimit: try TimelineLimit(10_000),
            since: try SyncToken("\(id)-s"), epoch: 1)
        let merged = try ServerOrderedBatch(room: room, events: [try redaction.batchEvent(in: room)], arrival: .liveSync, edges: .sync(edges))
        let cascade = RedactionCascade(eraser: DecryptionPayloads(decryption: crypto.decryption))
        let stored = try EventId(id)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                }
                _ = try cascade.settle(stored: [stored], room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
            }
        }
    }

    /// The ID `event`'s `redacted_by` resolves to through `event_ref`; nothing when the event is not redacted or the
    /// redaction's integer no longer has an `event_ref` row.
    func redactor(of event: EventId) async throws -> String? {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(RedactorProbe.ofEvent, event.rawValue).first }
    }

    /// The room's unread rows (scope, counts and certainty), in key order.
    func unread(of room: RoomId) async throws -> [UnreadProbeRow] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(UnreadProbe.ofRoom, room.rawValue) }
    }

    /// The reaction count aggregated on `event`.
    func reactions(on event: EventId) async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(RuleProbe.reactionCount, event.rawValue).first ?? 0 }
    }

    /// Undecryptable rows of `room`'s events.
    func undecryptable(in room: RoomId) async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(RuleProbe.undecryptable, room.rawValue).first ?? 0 }
    }

    /// The events holding a page boundary in `room`'s main sequence, oldest first.
    func boundaryEvents(of room: RoomId) async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(BoundaryEventsProbe.ofRoom, room.rawValue) }
    }

    /// Runs the job until it reports drained; returns, for each chunk, its outcome, the virtual-machine steps of its
    /// statements (`WriteTransaction.statementSteps` at the end of the chunk's body) and whether a forgotten room
    /// still waited when it began.
    func drainMeasuring(_ job: CompactionJob) async throws -> [MeasuredChunk] {
        var chunks: [MeasuredChunk] = []
        while true {
            let planning = try await readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
            guard case .chunk(let plan) = planning else {
                return chunks
            }
            let waiting = try await read { snapshot throws(StoreFailure) in try ForgottenRoomsProbe.waiting(in: snapshot) }
            let output = try await job.compute(plan)
            let chunk = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                let outcome = try job.commit(output, in: &txn)
                return MeasuredChunk(outcome: outcome, steps: txn.statementSteps, forgotten: waiting ? .roomWaiting : .noRoomWaiting)
            }.value
            chunks.append(chunk)
            guard chunks.count < 10_000 else {
                throw CompactionStoreError.neverDrained
            }
        }
    }
}

/// One committed chunk and the work of its statements.
struct MeasuredChunk: Sendable, Equatable {
    /// What the job reported.
    let outcome: JobOutcome
    /// The virtual-machine steps its body's statements ran.
    let steps: Int64
    /// Whether a forgotten room waited when the chunk began, which makes it a chunk of the forgotten-rooms phase.
    let forgotten: ForgottenRoomPresence

    /// Whether the chunk deleted rows of a forgotten room or evicted something (it reported rows).
    var processedRows: Int {
        if case .progressed(let processed) = outcome {
            return processed
        }
        return 0
    }
}

/// Whether a forgotten room waits for its deletion.
enum ForgottenRoomPresence: Sendable, Equatable {
    /// One waits: the chunk deletes part of it.
    case roomWaiting
    /// None waits.
    case noRoomWaiting
}

/// Writes the compaction record's settings, the default budget kept.
enum TestCompactionStateWrite: StoreStatement {
    /// The encrypted-history setting.
    case settings

    /// The setting.
    typealias Bindings = EncryptedHistoryRetention

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO compaction_state (id, last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes, encrypted_history)
        VALUES (1, 0, NULL, NULL, 1, 4000000000, ?1)
        ON CONFLICT (id) DO UPDATE SET encrypted_history = excluded.encrypted_history
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's newest opening.
enum TestRoomOpenedWrite: StoreStatement {
    /// One row.
    case row

    /// The room and the homeserver milliseconds.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO room_opened (room_nid, opened_ms) VALUES (?1, ?2)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the account's own membership of a room.
enum TestMembershipWrite: StoreStatement {
    /// `room_meta.own_membership`.
    case own

    /// The membership and the room.
    typealias Bindings = Parameters<OwnMembership, RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET own_membership = ?1 WHERE room_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a cached hierarchy page.
enum TestHierarchyWrite: StoreStatement {
    /// One page.
    case page

    /// The space's ID and the page number.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO space_hierarchy_cache (space_room_id, page, body, fetched_commit) VALUES (?1, ?2, x'7b7d', 0)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts and lookups of the rule tests.
enum RuleProbe: StoreQuery {
    /// Cached hierarchy pages of a space ID.
    case hierarchyPages
    /// The `event` row of an event ID.
    case eventRow
    /// The reactions aggregated on an event ID.
    case reactionCount
    /// Undecryptable rows of a room ID's events.
    case undecryptable

    /// A space, event or room ID.
    typealias Bindings = String
    /// A count, or a hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .hierarchyPages: "SELECT count(*) FROM space_hierarchy_cache WHERE space_room_id = ?1"
        case .eventRow: "SELECT 1 FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?1"
        case .reactionCount:
            "SELECT coalesce(sum(a.count), 0) FROM reaction_aggregate AS a JOIN event_ref AS r ON r.event_nid = a.target_nid WHERE r.event_id = ?1"
        case .undecryptable:
            """
            SELECT count(*) FROM undecryptable AS u JOIN event AS e ON e.event_nid = u.event_nid
            WHERE e.room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Resolves an event's `redacted_by` through `event_ref`.
enum RedactorProbe: StoreQuery {
    /// By the redacted event's ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The redaction's event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT b.event_id FROM event AS e JOIN event_ref AS t ON t.event_nid = e.event_nid JOIN event_ref AS b ON b.event_nid = e.redacted_by
        WHERE t.event_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One unread row of a room.
struct UnreadProbeRow: Sendable, Equatable, SQLRowDecodable {
    /// `UnreadScopeKind` code.
    let scope: Int64
    /// Unread messages.
    let unread: Int64
    /// Notifying ones.
    let notify: Int64
    /// Highlights.
    let highlight: Int64
    /// The uncertainty bitset.
    let certainty: Int64

    /// Decodes `thread, unread, notify, highlight, certainty`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        scope = try row.int64(0)
        unread = try row.int64(1)
        notify = try row.int64(2)
        highlight = try row.int64(3)
        certainty = try row.int64(4)
    }
}

/// Reads a room's unread rows.
enum UnreadProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One row.
    typealias Row = UnreadProbeRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.thread, u.unread, u.notify, u.highlight, u.certainty FROM room_unread AS u JOIN room_ref AS r ON r.room_nid = u.room_nid
        WHERE r.room_id = ?1 ORDER BY u.thread, u.root_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the events holding a page boundary in a room's main sequence.
enum BoundaryEventsProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// An event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id FROM timeline_page_boundary AS b
        JOIN timeline_sequence AS s ON s.sequence_id = b.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        JOIN timeline_item AS i ON i.sequence_id = b.sequence_id AND i.order_key = b.order_key
        JOIN event_ref AS e ON e.event_nid = i.event_nid
        WHERE r.room_id = ?1 AND s.role = 1 ORDER BY b.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
