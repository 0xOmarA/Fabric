import FabricCore
import FabricStore

/// A small schema module the store tests write through: primary items, a derived per-room total, and a
/// sealed column.
enum ProbeModule: SchemaModule {
    /// `probe`.
    static let id = SchemaModuleID("probe")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The probe tables.
    static let creation: [StaticString] = [
        "CREATE TABLE probe_item (id INTEGER PRIMARY KEY, room TEXT NOT NULL, label TEXT NOT NULL, amount INTEGER NOT NULL) STRICT",
        "CREATE TABLE probe_total (room TEXT PRIMARY KEY, total INTEGER NOT NULL) STRICT, WITHOUT ROWID",
        "CREATE TABLE probe_secret (row_key BLOB PRIMARY KEY, value BLOB NOT NULL) STRICT, WITHOUT ROWID",
    ]
    /// No steps.
    static let steps: [MigrationStep] = []

    /// The sealed column of `probe_secret`.
    static let secretColumn = SealedColumn(module: id, table: "probe_secret", column: "value")
}

/// The probe module at version 2, as a newer build would ship it: one additive step.
enum ProbeModuleV2: SchemaModule {
    /// `probe`.
    static let id = SchemaModuleID("probe")
    /// Version 2.
    static let currentVersion = ProbeVersions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The probe tables at version 2.
    static let creation: [StaticString] =
        ProbeModule.creation + ["ALTER TABLE probe_item ADD COLUMN note TEXT NOT NULL DEFAULT ''"]
    /// The step from version 1.
    static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first, statements: ["ALTER TABLE probe_item ADD COLUMN note TEXT NOT NULL DEFAULT ''"],
            followUp: .schemaOnly)
    ]
}

/// Versions used by the probe modules.
enum ProbeVersions {
    /// Version 2.
    static let two = try! SchemaVersion.first.next()
}

/// Inserts one probe item.
enum ProbeInsert {
    /// Room, label, amount.
    static let item: some StoreStatement<Parameters<String, String, Int64>> = ProbeModule.statement(
        "INSERT INTO probe_item (room, label, amount) VALUES (?, ?, ?)"
    )
}

/// Inserts `count` filler items into one room in one statement, so a test can give the store many pages quickly.
enum ProbeFill {
    /// The fill.
    /// Binds the count and the room.
    static let items: some StoreStatement<Parameters<Int64, String>> = ProbeModule.statement(
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
        INSERT INTO probe_item (room, label, amount) SELECT ?2, printf('filler item number %08d', i), 1 FROM n
        """
    )
}

/// Rewrites every probe item, touching every page of the table.
enum ProbeTouchAll {
    /// The rewrite.
    static let items: some StoreStatement<NoBindings> = ProbeModule.statement("UPDATE probe_item SET amount = amount + 1")
}

/// Reads probe items.
enum ProbeLabels {
    /// Every label in insertion order.
    static let all: some StoreQuery<NoBindings, String> = ProbeModule.query("SELECT label FROM probe_item ORDER BY id")
}

/// A derived total row.
struct ProbeTotalRow: SQLRowDecodable, Sendable, Equatable {
    /// The room.
    let room: String
    /// The total.
    let total: Int64

    /// Decodes `room, total`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        total = try row.int64(1)
    }

    /// A row from its parts.
    init(room: String, total: Int64) {
        self.room = room
        self.total = total
    }
}

/// Reads totals of one room.
enum ProbeTotals: StoreQuery {
    /// The stored total.
    case stored
    /// The total recomputed from the room's items.
    case computed

    /// The room.
    typealias Bindings = String
    /// One total.
    typealias Row = ProbeTotalRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .stored: "SELECT room, total FROM probe_total WHERE room = ?"
        case .computed: "SELECT room, sum(amount) FROM probe_item WHERE room = ? GROUP BY room"
        }
    }
    /// The probe module.
    var module: SchemaModuleID { ProbeModule.id }
}

/// Replaces one room's total with the sum of its items.
enum ProbeTotalRecompute {
    /// The recomputation.
    /// Binds the room.
    static let room: some StoreStatement<String> = ProbeModule.statement(
        """
        INSERT INTO probe_total (room, total)
        SELECT ?1, coalesce((SELECT sum(amount) FROM probe_item WHERE room = ?1), 0)
        ON CONFLICT (room) DO UPDATE SET total = excluded.total
        """
    )
}

/// Overwrites one room's total with an arbitrary value (a test-only fault: a wrong incremental result).
enum ProbeTotalForce {
    /// The overwrite.
    /// Binds the room and the value.
    static let room: some StoreStatement<Parameters<String, Int64>> = ProbeModule.statement(
        "INSERT INTO probe_total (room, total) VALUES (?1, ?2) ON CONFLICT (room) DO UPDATE SET total = excluded.total"
    )
}

/// Writes and reads the sealed probe column.
enum ProbeSecretWrite {
    /// Upserts one sealed value.
    /// Row key and sealed value.
    static let put: some StoreStatement<Parameters<[UInt8], SealedBlob>> = ProbeModule.statement(
        "INSERT INTO probe_secret (row_key, value) VALUES (?, ?) ON CONFLICT (row_key) DO UPDATE SET value = excluded.value"
    )
}

/// Reads one sealed probe value.
enum ProbeSecretRead {
    /// Binds the row key.
    static let value: some StoreQuery<[UInt8], [UInt8]> = ProbeModule.query("SELECT value FROM probe_secret WHERE row_key = ?")
}

/// A per-room projection over probe items: the total of each dirty room's amounts.
struct RoomTotals: Projection {
    /// `ProbeRoomTotals`.
    static let name = ProjectionName("ProbeRoomTotals")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Items are timeline input.
    static let inputs: Set<InputKind> = [.timeline]
    /// Totals feed summaries.
    static let output = InputKind.summary

    /// Recomputes every dirty room.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        for scope in dirty.scopes(of: .timeline) {
            try rebuild(scope, in: &txn)
        }
    }

    /// Recomputes one room from its items.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .room(let room) = scope else {
            return
        }
        try txn.execute(
            ProbeTotalRecompute.room, room.rawValue, effect: .changes([.summary: [scope]]))
    }

    /// The digest of the total a rebuild would write.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .room(let room) = scope else {
            return ProjectionDigester().finish()
        }
        return Self.digest(try snapshot.query(ProbeTotals.computed, room.rawValue))
    }

    /// The digest of the stored total.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .room(let room) = scope else {
            return ProjectionDigester().finish()
        }
        return Self.digest(try snapshot.query(ProbeTotals.stored, room.rawValue))
    }

    /// Digests total rows.
    private static func digest(_ rows: [ProbeTotalRow]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        rows.forEach { row in
            digester.add(row.room)
            digester.add(row.total)
        }
        return digester.finish()
    }
}

/// A per-event projection that consumes `timeline` and writes nothing.
struct PerEventProbe: Projection {
    /// `ProbePerEvent`.
    static let name = ProjectionName("ProbePerEvent")
    /// Per event.
    static let stage = ProjectionStage.perEvent
    /// Timeline.
    static let inputs: Set<InputKind> = [.timeline]
    /// Relations.
    static let output = InputKind.relations

    /// Writes nothing.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// Writes nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        ProjectionDigester().finish()
    }
}

/// A per-room projection that wrongly marks `timeline`, an input of the per-event stage, while it runs.
struct EarlierStageMarker: Projection {
    /// `ProbeEarlierStageMarker`.
    static let name = ProjectionName("ProbeEarlierStageMarker")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Relations.
    static let inputs: Set<InputKind> = [.relations, .timeline]
    /// Unread counts.
    static let output = InputKind.unreadCounts

    /// Inserts an item and declares a timeline change: a projection-order bug.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            ProbeInsert.item, Parameters("!fault:example.org", "from-projection", Int64(1)),
            effect: .changes([.timeline: [.account]]))
    }
    /// Writes nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        ProjectionDigester().finish()
    }
}

/// A module whose statements read the probe module's tables, as EI's read FabricAccount's `identity_binding`.
enum ProbeDependentModule: SchemaModule {
    /// `probe_dependent`.
    static let id = SchemaModuleID("probe_dependent")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// One table.
    static let creation: [StaticString] = ["CREATE TABLE probe_dependent (id INTEGER PRIMARY KEY) STRICT"]
    /// No steps.
    static let steps: [MigrationStep] = []
    /// The probe module.
    static let requires = [ProbeModule.id]
}
