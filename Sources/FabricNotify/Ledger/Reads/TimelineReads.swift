internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The ledger's reads of DC's timeline tables inside the writer's transaction (the placements, gaps and room
/// facts of DC 21.1's `LedgerReadModel`, read directly because DC exposes no such type yet; change record
/// CR-W7-6).
///
/// Every read is an indexed point or neighbour lookup: the item of an event through `timeline_item_event`, the
/// neighbours of a key through the primary key, and a room's gaps, of which DC keeps a handful per room.
enum TimelineReads {
    /// The room's own-membership facts, `nil` for a room without `room_meta`.
    static func meta(of room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> LedgerRoomMeta? {
        try txn.query(LedgerRoomMetaQuery.ofRoom, room).first
    }

    /// The room's main sequence, if it exists.
    static func mainSequence(of room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SequenceID? {
        try txn.query(LedgerMainSequenceQuery.ofRoom, room).first?.sequence
    }

    /// Where an event is placed, if it is.
    static func placement(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventPlacement? {
        try txn.query(EventPlacementQuery.ofEvent, event).first
    }

    /// The key of the newest main item that existed before the transaction building `commit`.
    static func newestEarlierItem(in sequence: SequenceID, before commit: Int64, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [UInt8]?
    {
        try txn.query(NewestEarlierItemQuery.ofSequence, Parameters(sequence, commit)).first
    }

    /// The item directly before `key` in `sequence`.
    static func item(before key: [UInt8], in sequence: SequenceID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> NeighbourItem? {
        try txn.query(NeighbourItemQuery.before, Parameters(sequence, key)).first
    }

    /// The gaps of a main sequence with their keys and fill state.
    static func gaps(of sequence: SequenceID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [MainGap] {
        try txn.query(MainGapsQuery.ofSequence, sequence)
    }
}

/// A room's own-membership facts (`room_meta`).
struct LedgerRoomMeta: Sendable, Equatable, SQLRowDecodable {
    /// The user's membership.
    let membership: OwnMembership
    /// The epoch every own transition into an active membership moves.
    let membershipEpoch: Int64

    /// Decodes `own_membership, membership_epoch`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.code(OwnMembership.self, 0)
        membershipEpoch = try row.int64(1)
    }
}

/// Where one event is placed.
struct EventPlacement: Sendable, Equatable, SQLRowDecodable {
    /// The sequence.
    let sequence: SequenceID
    /// Main or island.
    let role: SequenceRole
    /// The key.
    let key: [UInt8]
    /// The commit that inserted the item (a fold re-inserts it).
    let insertedCommit: Int64

    /// Decodes `sequence_id, role, order_key, inserted_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        role = try row.code(SequenceRole.self, 1)
        key = try row.blob(2)
        insertedCommit = try row.int64(3)
    }
}

/// One sequence ID.
struct SequenceRow: Sendable, Equatable, SQLRowDecodable {
    /// The sequence.
    let sequence: SequenceID

    /// Decodes `sequence_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
    }
}

/// An item next to a key.
struct NeighbourItem: Sendable, Equatable, SQLRowDecodable {
    /// Its key.
    let key: [UInt8]
    /// Event, gap or boundary.
    let kind: ItemKind
    /// The gap, for gap items.
    let gap: GapID?
    /// The commit that inserted it.
    let insertedCommit: Int64

    /// Decodes `order_key, kind, gap_id, inserted_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.blob(0)
        kind = try row.code(ItemKind.self, 1)
        gap = try row.optionalInt64(2).map { value throws(StoreFailure) in
            do {
                return try GapID(value)
            } catch {
                throw row.failure(2, .outOfRange)
            }
        }
        insertedCommit = try row.int64(3)
    }
}

/// One gap of a main sequence.
struct MainGap: Sendable, Equatable, SQLRowDecodable {
    /// The gap.
    let gap: GapID
    /// Its key.
    let key: [UInt8]
    /// Its fill state.
    let fill: GapFill
    /// The commit that inserted its item (creation, or a fold of an island gap into main).
    let insertedCommit: Int64
    /// The commit that created the gap row (a coalesced survivor keeps the earlier of the two, DC 7.3).
    let createdCommit: Int64

    /// Decodes `gap_id, order_key, fill, inserted_commit, created_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        gap = try row.gapID(0)
        key = try row.blob(1)
        fill = try row.code(GapFill.self, 2)
        insertedCommit = try row.int64(3)
        createdCommit = try row.int64(4)
    }
}

/// Reads `room_meta`.
enum LedgerRoomMetaQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = LedgerRoomMeta

    /// The SQL.
    var sql: StaticString { "SELECT own_membership, membership_epoch FROM room_meta WHERE room_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// Reads a room's main sequence.
enum LedgerMainSequenceQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The sequence.
    typealias Row = SequenceRow

    /// The SQL; served by `timeline_sequence_main`.
    var sql: StaticString { "SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?1 AND role = 1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// Reads where an event is placed.
enum EventPlacementQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The placement.
    typealias Row = EventPlacement

    /// The SQL; served by `timeline_item_event`.
    var sql: StaticString {
        """
        SELECT ti.sequence_id, s.role, ti.order_key, ti.inserted_commit
        FROM timeline_item AS ti JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id WHERE ti.event_nid = ?1
        """
    }
    /// `notify`, reading DC's tables.
    var module: SchemaModuleID { .notify }
    /// Runs per marked event.
    var heat: StatementHeat { .hot }
}

/// Reads the newest item inserted before a commit.
enum NewestEarlierItemQuery: StoreQuery {
    /// In one sequence.
    case ofSequence

    /// The sequence and the commit being built.
    typealias Bindings = Parameters<SequenceID, Int64>
    /// The key.
    typealias Row = [UInt8]

    /// The SQL; walks the primary key backwards past the items of the current commit only.
    var sql: StaticString {
        "SELECT order_key FROM timeline_item WHERE sequence_id = ?1 AND inserted_commit < ?2 ORDER BY order_key DESC LIMIT 1"
    }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per join transition.
    var heat: StatementHeat { .hot }
}

/// Reads the item next to a key.
enum NeighbourItemQuery: StoreQuery {
    /// The item directly before the key.
    case before

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, [UInt8]>
    /// The item.
    typealias Row = NeighbourItem

    /// The SQL; served by the primary key.
    var sql: StaticString {
        """
        SELECT order_key, kind, gap_id, inserted_commit FROM timeline_item WHERE sequence_id = ?1 AND order_key < ?2
        ORDER BY order_key DESC LIMIT 1
        """
    }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per vanished gap and per gap-fill page.
    var heat: StatementHeat { .hot }
}

/// Reads a main sequence's gaps.
enum MainGapsQuery: StoreQuery {
    /// Every gap of the sequence, oldest first.
    case ofSequence

    /// The sequence.
    typealias Bindings = SequenceID
    /// One gap.
    typealias Row = MainGap

    /// The SQL; it seeks `timeline_gap_sequence`, so it reads the sequence's own gaps and never a row per stored room.
    var sql: StaticString {
        """
        SELECT g.gap_id, ti.order_key, g.fill, ti.inserted_commit, g.created_commit FROM timeline_gap AS g JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        WHERE g.sequence_id = ?1 ORDER BY ti.order_key
        """
    }
    /// `notify`, reading DC's tables.
    var module: SchemaModuleID { .notify }
    /// Runs per dirty room with timeline marks.
    var heat: StatementHeat { .hot }
}

/// Main-sequence keys as the ledger compares them: stored bytes, with the "after X" form of a horizon.
enum OrderBytes {
    /// The smallest inclusive bound strictly above `key`: `key` followed by one zero byte. Stored keys never end
    /// in a zero byte (DC 7.1), so every key above `key` sorts at or after this bound.
    static func after(_ key: [UInt8]) -> [UInt8] {
        key + [0]
    }

    /// The bound below every key (the sequence start).
    static let start: [UInt8] = []

    /// Whether `lhs` sorts before `rhs` as stored bytes.
    static func precedes(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        lhs.lexicographicallyPrecedes(rhs)
    }
}
