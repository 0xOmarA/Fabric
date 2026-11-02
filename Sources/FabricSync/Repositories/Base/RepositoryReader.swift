package import FabricStore

/// The base every DC repository reads through: one reader snapshot per call, its store version, and the
/// state of data migrations that make the repository's area wait (DC 1.2, 2.6, 21.1).
///
/// Any process builds repositories over its `ReaderPool`; they are `Sendable` structs and never hold a
/// snapshot between calls. The migration state is read in the same snapshot as the value, so a page and the
/// "migrating" banner beside it always describe the same store version.
///
/// ```swift
/// let reader = RepositoryReader(readers: pool, area: .roomList, migrations: catalog)
/// let page = try await reader.read { snapshot throws(StoreFailure) in try snapshot.query(...) }
/// ```
package struct RepositoryReader: Sendable {
    /// The reader connections.
    private let readers: ReaderPool
    /// The area whose waiting data migrations are reported.
    private let area: RepositoryArea
    /// The build's data migrations with their readiness.
    private let migrations: DataMigrationCatalog

    /// A reader for one repository area.
    package init(readers: ReaderPool, area: RepositoryArea, migrations: DataMigrationCatalog) {
        self.readers = readers
        self.area = area
        self.migrations = migrations
    }

    /// Runs `body` on one snapshot and returns its value with the snapshot's version and migration state.
    package func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> RepositoryRead<Value> {
        let area = area
        let migrations = migrations
        let versioned = try await readers.read { snapshot throws(StoreFailure) in
            let value = try body(snapshot)
            let steps = snapshot.statementSteps
            return SnapshotResult(
                value: value, statementSteps: steps,
                migration: migrations.state(of: area, running: try snapshot.runningMigrationJobs()))
        }
        return RepositoryRead(
            value: versioned.value.value, version: versioned.version, migration: versioned.value.migration,
            statementSteps: versioned.value.statementSteps)
    }
}

/// A repository result: the value, the store version it reflects, and whether a data migration the area
/// waits for is still running.
package struct RepositoryRead<Value: Sendable>: Sendable {
    /// The value.
    package let value: Value
    /// The store version of the snapshot.
    package let version: StoreVersion
    /// `complete`, or the progress of the slowest running data migration the area waits for.
    package let migration: DataMigrationState
    /// The SQLite steps the repository's own statements ran in the snapshot (`ReadTransaction.statementSteps`
    /// before the migration state is read): the work of the read, which Law 11 bounds by what it returns. Tests
    /// compare it across store sizes (docs/TESTING.md rule 4); nothing decides on it.
    package let statementSteps: Int64
}

/// What one snapshot produced, before the version is attached.
private struct SnapshotResult<Value: Sendable>: Sendable {
    /// The body's value.
    let value: Value
    /// The steps the body's statements ran.
    let statementSteps: Int64
    /// The area's migration state in the same snapshot.
    let migration: DataMigrationState
}
