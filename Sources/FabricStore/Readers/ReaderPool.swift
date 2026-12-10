package import FabricCore
internal import FabricSQLite
internal import Synchronization

/// Read-only connections with their own serial executors (backbone 2.3, 6.1).
///
/// Built with the account's `SealingKeyProvider`, so a `ReadTransaction` unseals sealed columns through the
/// same codec as the writer (DC 22, row 22.8). Any process may build one, owner of the account or not: its connections
/// are opened read-only (`SQLITE_OPEN_READONLY`), so nothing done through them, a statement, a checkpoint or their close,
/// can write the store.
///
/// ```swift
/// let pool = try ReaderPool(store: store, connections: .forRole(.app), profile: .app, sealing: keys)
/// let page = try await pool.read { snapshot in try snapshot.query(RoomQuery.firstPage, NoBindings()) }
/// ```
package struct ReaderPool: Sendable {
    /// The readers, each on its own queue.
    private let readers: [StoreReader]
    /// Tracks reads already assigned to each connection.
    private let load: ReaderLoad

    /// Opens `connections` readers on the store, counted in `census` until the pool's last copy goes (backbone 6.4).
    /// With `searchFile`, each reader also attaches the search file read-only as `search` (DC 2.8), so one snapshot
    /// reads both files: the search side's pool, which no other read uses.
    package init(
        store: StoreLocation, connections: ReaderCount, profile: ConnectionProfile, sealing: any SealingKeyProvider,
        census: ResourceCensus = .standalone(), searchFile: SearchFileAttachment? = nil
    ) throws(StoreFailure) {
        let opener = ConnectionOpener(kind: .accountStore, profile: profile, census: census, searchFile: searchFile)
        let work = StoreReadWork.of(store.paths.store)
        var readers: [StoreReader] = []
        for _ in 0..<connections.value {
            let connection = try opener.open(store.paths.store, as: .reader)
            readers.append(StoreReader(connection: connection, sealing: sealing, work: work))
        }
        self.readers = readers
        load = ReaderLoad(count: readers.count)
    }

    /// How many reader connections the pool holds.
    package var connections: Int {
        readers.count
    }

    /// Runs body on one snapshot; returns the value with the version it reflects.
    package func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        let index = load.reserve()
        defer { load.release(index) }
        return try await readers[index].read(body)
    }
}

/// How many reader connections a pool opens (backbone 6.1: app 4, agent 1, host 2).
package struct ReaderCount: Sendable, Hashable {
    /// The number of connections, at least one.
    package let value: Int

    /// Validates a positive count.
    package init(_ value: Int) throws(ReaderCountError) {
        guard value >= 1 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// The count for a process role.
    package static func forRole(_ role: ProcessRole) -> ReaderCount {
        switch role {
        case .app: ReaderCount(validated: 4)
        case .agent: ReaderCount(validated: 1)
        case .host: ReaderCount(validated: 2)
        }
    }

    /// Wraps a count known to be valid.
    private init(validated value: Int) {
        self.value = value
    }
}

/// Finds an idle reader first and spreads queued reads across busy connections.
private final class ReaderLoad: Sendable {
    private struct State: Sendable {
        var pending: [Int]
        var next = 0
    }

    private let state: Mutex<State>

    init(count: Int) {
        state = Mutex(State(pending: Array(repeating: 0, count: count)))
    }

    func reserve() -> Int {
        state.withLock { state in
            let count = state.pending.count
            var index = state.next
            for offset in 1..<count where state.pending[index] > 0 {
                let candidate = (state.next + offset) % count
                if state.pending[candidate] < state.pending[index] {
                    index = candidate
                }
            }
            state.pending[index] += 1
            state.next = (index + 1) % count
            return index
        }
    }

    func release(_ index: Int) {
        state.withLock { $0.pending[index] -= 1 }
    }
}

/// One reader connection on its own queue.
actor StoreReader {
    /// The reader's queue (see `StoreExecutors.swift`).
    nonisolated let queue = StoreQueue(label: "app.fabric.store.reader")
    /// The read-only connection.
    private let connection: SQLiteConnection
    /// The sealing key source.
    private let sealing: any SealingKeyProvider
    /// The store's read tally, which every snapshot's queries add to.
    private let work: StoreReadWork

    /// A reader over an open connection, counting its snapshots' queries in `work`.
    init(connection: SQLiteConnection, sealing: any SealingKeyProvider, work: StoreReadWork) {
        self.connection = connection
        self.sealing = sealing
        self.work = work
    }

    /// Runs `body` in one read transaction and returns its value with the snapshot's version.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Versioned<Value> {
        try StatementRunner.script("BEGIN", on: connection)
        do {
            let version = try snapshotVersion()
            let transaction = ReadTransaction(version: version, connection: connection, sealing: sealing, work: work)
            let value = try body(transaction)
            try StatementRunner.script("COMMIT", on: connection)
            return Versioned(value: value, version: version)
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
    }

    /// The version of the snapshot the first read establishes.
    private func snapshotVersion() throws(StoreFailure) -> StoreVersion {
        let row = try CoreQueries.single(StatementRunner.rows(SnapshotVersionQuery.current, NoBindings(), on: connection))
        return row.version
    }
}

/// Reads the version of a snapshot.
private enum SnapshotVersionQuery: StoreQuery {
    /// Generation and commit counter.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The two counters.
    typealias Row = SnapshotVersionRow

    /// The SQL.
    var sql: StaticString {
        "SELECT o.generation, m.commit_seq FROM ownership AS o, store_meta AS m WHERE o.id = 1 AND m.id = 1"
    }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// One snapshot's version.
private struct SnapshotVersionRow: SQLRowDecodable, Sendable {
    /// The version.
    let version: StoreVersion

    /// Decodes `generation, commit_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawGeneration = try row.int64(0)
        let rawSeq = try row.int64(1)
        do {
            version = StoreVersion(generation: try OwnershipGeneration(rawGeneration), commitSeq: try CommitSeq(rawSeq))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// Why a reader count was refused.
package enum ReaderCountError: Error, Sendable, Equatable {
    /// A pool has at least one connection.
    case notPositive(Int)
}
