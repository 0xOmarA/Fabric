import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// Reads `FixtureContent`'s samples back through this build's readers, as lines that compare as text.
enum FixtureSamples {
    /// The lines the fixture of `module` at `version` must read back after migrating to head: `expected(_:)`, but
    /// `sync-v5`'s `!alpha` lists the counts of its counted timeline (`FixtureContent.countedFixtures`).
    static func expected(_ module: SchemaModuleID, _ version: SchemaVersion) -> [String] {
        if module == SchemaModuleID("work") {
            // Versions 1 to 3 have no bounds' table; the upgrade creates it empty, and the version 4 fixture holds one row,
            // which the step to 5 gives no wait (the engine gives it one at its first look); the version 5 fixture's row
            // waited ten minutes.
            return expected(module) + [
                "intent_bound \(version.value >= 4 ? "1794700800000" : "none")", "intent_bound_wait \(version.value >= 5 ? "600000" : "none")",
            ]
        }
        guard module == .sync, version == .fifth else {
            return expected(module)
        }
        return expected(module).map { line in
            line == "list !alpha:fixture.example rooms Alpha empty healthy 2/1/0 bits 0 no"
                ? "list !alpha:fixture.example rooms Alpha empty healthy 1/1/0 bits 1 no" : line
        }
    }

    /// The lines every fixture of `module` must read back after migrating to head.
    static func expected(_ module: SchemaModuleID) -> [String] {
        switch module {
        case .core:
            ["lifecycle 2", "quarantine room:!alpha:fixture.example deltas 2 items 1"]
        case .dataCore:
            [
                "room !alpha:fixture.example room#1", "room !beta:fixture.example room#2",
                "user @alice:fixture.example user#1", "user @bob:fixture.example user#2",
                "event $a1 event#1 in room#1", "event $a2 event#2 in room#1", "event $b1 event#3 in room#2",
                "reverse room#2 !beta:fixture.example", "job fixture.pending cursor after(7) processed 7 of 10",
                "identity user 1 device FIXTUREDEV",
            ]
        case .sync:
            [
                "position streaming s72_fixture epoch 3 digest 32 received 86400000000000",
                "list !beta:fixture.example favourites Beta failed degraded notCounted",
                "list !alpha:fixture.example rooms Alpha empty healthy 2/1/0 bits 0 no",
                "encryption room#1 encrypted m.megolm.v1.aes-sha2 event#1 period 3600000 messages 50 encryptionStateMissingOrInvalid",
                "encryption room#2 unencrypted initialSyncSnapshot commit 1",
                "items 3 gaps 1 receipts 1 accountData 2 members 1 state 1",
            ]
        case .search:
            ["fts tokalpha 4096", "coverage room 1 indexed 1", "directory Alpha"]
        case SchemaModuleID("work"):
            ["intents 1", "job_mark fixtureJob 2"]
        default:
            []
        }
    }

    /// The lines `module`'s samples read in the store behind `readers`.
    static func read(_ module: SchemaModuleID, readers: ReaderPool) async throws -> [String] {
        switch module {
        case .sync:
            return try await syncLines(readers)
        default:
            return try await readers.read { txn throws(StoreFailure) in try lines(module, txn) }.value
        }
    }

    /// The lines of the inbox fixture.
    static func inboxLines(_ inbox: InboxWriter) async throws -> [String] {
        try await inbox.entries(limit: 10).map { entry in
            switch entry {
            case .readable(let row):
                "command \(row.id) \(row.kind.rawValue) v\(row.payloadVersion.value) \(String(decoding: row.envelope, as: UTF8.self)) "
                    + (row.stamp.map { "written \($0.wall) mono \($0.continuous.map(String.init) ?? "none") build \(Self.hex($0.build))" } ?? "unstamped")
            case .unreadable(let sequence, _, _):
                "unreadable \(sequence.value)"
            }
        }
    }

    /// `bytes` as lower-case hex digits.
    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// The expected lines of the inbox fixture at this build's version (2: stamped).
    static var expectedInbox: [String] {
        ["command \(FixtureContent.commandID) fixture.send v1 {\"body\":\"fixture\"} written 1794700800000 mono 5000000 build 09090909090909090909090909090909"]
    }

    /// The expected lines of the version 1 inbox fixture opened by this build: the row kept, unstamped.
    static var expectedInboxFromVersionOne: [String] {
        ["command \(FixtureContent.commandID) fixture.send v1 {\"body\":\"fixture\"} unstamped"]
    }

    /// The sync lines: the stream position, the room list's first page, each room's encryption and row counts.
    private static func syncLines(_ readers: ReaderPool) async throws -> [String] {
        let pages = RoomListPages(reader: RepositoryReader(readers: readers, area: .roomList, migrations: .empty))
        let page = try await pages.firstPage(limit: try PageLimit(60)).value
        let snapshot = try await readers.read { txn throws(StoreFailure) in
            SyncSnapshotLines(
                position: positionLine(try txn.streamPosition()), encryption: try encryptionLines(txn),
                counts: try countLine(txn))
        }.value
        return [snapshot.position] + page.items.map(listLine) + snapshot.encryption + [snapshot.counts]
    }

    /// The lines of the modules read in one snapshot.
    private static func lines(_ module: SchemaModuleID, _ txn: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        switch module {
        case .core:
            let quarantine = try txn.query(SampleQuarantineQuery.rows, NoBindings())
            return try txn.query(SampleScalarQuery.lifecycle, NoBindings()).map { "lifecycle \($0)" } + quarantine
        case .dataCore:
            return try dataCoreLines(txn)
        case .search:
            let fts = try txn.query(SampleSearchQuery.tokenMatch, NoBindings()).map { "fts tokalpha \($0)" }
            let coverage = try txn.query(SampleSearchQuery.coverage, NoBindings()).map { "coverage room 1 indexed \($0)" }
            return fts + coverage + (try txn.query(SampleTextQuery.directory, NoBindings())).map { "directory \($0)" }
        case SchemaModuleID("work"):
            let intents = try txn.query(SampleScalarQuery.intents, NoBindings()).map { "intents \($0)" }
            let bounds = try txn.query(SampleScalarQuery.intentBound, NoBindings())
            let waits = try txn.query(SampleBoundWaitQuery.sample, NoBindings())
            return intents + (try txn.query(SampleScalarQuery.jobMark, NoBindings())).map { "job_mark fixtureJob \($0)" }
                + ["intent_bound \(bounds.first.map(String.init) ?? "none")", "intent_bound_wait \(waits.first ?? "none")"]
        default:
            return []
        }
    }

    /// The interning, job and identity lines.
    private static func dataCoreLines(_ txn: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        let rooms = try FixtureContent.rooms.map { text throws(StoreFailure) in
            "room \(text) \(describe(try txn.lookup(try FixtureIDs.room(text))))"
        }
        let users = try FixtureContent.users.map { text throws(StoreFailure) in
            "user \(text) \(describe(try txn.lookup(try FixtureIDs.user(text))))"
        }
        let events = try FixtureContent.events.map { event throws(StoreFailure) in
            switch try txn.lookup(try FixtureIDs.event(event.id)) {
            case .interned(let reference): "event \(event.id) \(reference.nid) in \(reference.container)"
            case .notInterned: "event \(event.id) not interned"
            }
        }
        guard let beta = try? RoomNid(2) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "room#2"))
        }
        let reverse = try txn.identifier(of: beta)
        let job =
            switch try txn.migrationJob(FixtureContent.job) {
            case .running(let progress):
                "job \(progress.job.rawValue) cursor \(progress.cursor.key) processed \(progress.fraction.processed) of \(progress.fraction.total)"
            case .complete: "job complete"
            }
        let identity = try txn.query(SampleTextQuery.identity, NoBindings()).map { "identity \($0)" }
        return rooms + users + events + ["reverse room#2 \(describe(reverse))", job] + identity
    }

    /// A lookup as text.
    private static func describe<Value>(_ lookup: InternLookup<Value>) -> String {
        switch lookup {
        case .interned(let value): "\(value)"
        case .notInterned: "not interned"
        }
    }

    /// The stream position as text.
    private static func positionLine(_ position: StoredStreamPosition) -> String {
        switch position {
        case .notStarted:
            "position not started"
        case .stored(let record):
            switch record.phase {
            case .awaitingSkeleton: "position awaiting epoch \(record.continuityEpoch)"
            case .streaming(let token):
                "position streaming \(token.rawValue) epoch \(record.continuityEpoch) digest \(record.filterDigest.count)\(receiptText(record.receipt))"
            }
        }
    }

    /// The receipt part of the position line: ` received <nanoseconds>` when the position holds a machine receipt.
    private static func receiptText(_ receipt: ReceiptStamp) -> String {
        switch receipt {
        case .machine(let stamp): " received \(stamp.nanoseconds)"
        case .unstamped: ""
        }
    }

    /// Each sample room's encryption as `RoomEncryptionStore` reads it, rotation limits included.
    private static func encryptionLines(_ txn: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        try (1...Int64(FixtureContent.rooms.count)).map { value throws(StoreFailure) in
            guard let room = try? RoomNid(value) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "room#\(value)"))
            }
            return encryptionLine(room, try RoomEncryptionStore.encryption(of: room, in: txn))
        }
    }

    /// One room's encryption as text.
    private static func encryptionLine(_ room: RoomNid, _ encryption: RoomEncryption) -> String {
        switch encryption {
        case .unknown:
            "encryption \(room) unknown"
        case .unencrypted(let confirmation):
            "encryption \(room) unencrypted \(confirmation.evidence) commit \(confirmation.commit)"
        case .encrypted(let settings, let downgrade):
            "encryption \(room) encrypted \(settings.algorithm.wireValue) \(settings.event) period \(rotationText(settings.rotation.period)) messages \(rotationText(settings.rotation.messages)) \(downgrade)"
        }
    }

    /// One rotation limit as text.
    private static func rotationText(_ setting: RotationSetting) -> String {
        switch setting {
        case .specDefault: "default"
        case .declared(let value): "\(value)"
        }
    }

    /// One room-list row as text.
    private static func listLine(_ row: RoomListRow) -> String {
        let unread =
            switch row.unread {
            case .counted(let totals):
                "\(totals.unread)/\(totals.notify)/\(totals.highlight) bits \(totals.uncertainty.rawValue) \(totals.marked)"
            case .notCounted: "notCounted"
            }
        return
            "list \(row.room.rawValue) \(row.section) \(String(decoding: row.displayName.bytes, as: UTF8.self)) \(row.sendQueue) \(row.health) \(unread)"
    }

    /// Row counts of the sync tables.
    private static func countLine(_ txn: borrowing ReadTransaction) throws(StoreFailure) -> String {
        let counts = try SampleCountQuery.allCases.map { query throws(StoreFailure) in
            try txn.query(query, NoBindings()).first ?? -1
        }
        return "items \(counts[0]) gaps \(counts[1]) receipts \(counts[2]) accountData \(counts[3]) members \(counts[4]) state \(counts[5])"
    }
}

/// The sync lines read in one snapshot.
private struct SyncSnapshotLines {
    /// The stream position.
    let position: String
    /// Each sample room's encryption.
    let encryption: [String]
    /// The row counts.
    let counts: String
}

/// Single integers of the core and work samples.
enum SampleScalarQuery: StoreQuery {
    /// `store_meta.lifecycle`.
    case lifecycle
    /// The number of intents.
    case intents
    /// The sample job mark's priority.
    case jobMark
    /// The sample intent's bound start (work version 4).
    case intentBound

    /// No parameters.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .lifecycle: "SELECT lifecycle FROM store_meta WHERE id = 1"
        case .intents: "SELECT count(*) FROM intent"
        case .jobMark: "SELECT priority FROM job_mark WHERE job = 'fixtureJob'"
        case .intentBound: "SELECT since_ms FROM intent_bound WHERE intent_id = x'000102030405060708090A0B0C0D0E0F'"
        }
    }

    /// The core module.
    var module: SchemaModuleID { .core }
}

/// The quarantine sample as text.
enum SampleQuarantineQuery: StoreQuery {
    /// One line per quarantined scope.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The line.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT 'quarantine ' || q.scope || ' deltas ' || q.deltas || ' items ' ||
               (SELECT count(*) FROM quarantine_item AS i WHERE i.scope = q.scope)
        FROM quarantine AS q ORDER BY q.scope
        """
    }

    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Text samples.
enum SampleTextQuery: StoreQuery {
    /// The store identity.
    case identity
    /// The room directory's prefix match.
    case directory

    /// No parameters.
    typealias Bindings = NoBindings
    /// The text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .identity: "SELECT 'user ' || user_nid || ' device ' || device_id FROM store_identity WHERE id = 1"
        case .directory: "SELECT name FROM room_directory_word WHERE room_directory_word MATCH 'alp*'"
        }
    }

    /// The data-core module.
    var module: SchemaModuleID { .dataCore }
}

/// Search samples.
enum SampleSearchQuery: StoreQuery {
    /// The documents matching the sample token.
    case tokenMatch
    /// The sample room's indexed count.
    case coverage

    /// No parameters.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .tokenMatch: "SELECT rowid FROM search_fts WHERE search_fts MATCH 'tokalpha'"
        case .coverage: "SELECT indexed FROM search_coverage WHERE room_nid = 1"
        }
    }

    /// The search module.
    var module: SchemaModuleID { .search }
}

/// Row counts of the sync sample tables.
enum SampleCountQuery: StoreQuery, CaseIterable {
    /// `timeline_item`.
    case items
    /// `timeline_gap`.
    case gaps
    /// `receipt`.
    case receipts
    /// `account_data`.
    case accountData
    /// `room_member`.
    case members
    /// `room_state`.
    case state

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .items: "SELECT count(*) FROM timeline_item"
        case .gaps: "SELECT count(*) FROM timeline_gap"
        case .receipts: "SELECT count(*) FROM receipt"
        case .accountData: "SELECT count(*) FROM account_data"
        case .members: "SELECT count(*) FROM room_member"
        case .state: "SELECT count(*) FROM room_state"
        }
    }

    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// The sample intent's wait at its bound's mark (work version 5), `none` while the row has none.
enum SampleBoundWaitQuery: StoreQuery {
    /// The sample intent's.
    case sample

    /// No parameters.
    typealias Bindings = NoBindings
    /// The wait in milliseconds, or `none`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT CASE WHEN waited_ms IS NULL THEN 'none' ELSE CAST(waited_ms AS TEXT) END
        FROM intent_bound WHERE intent_id = x'000102030405060708090A0B0C0D0E0F'
        """
    }

    /// The work module.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
