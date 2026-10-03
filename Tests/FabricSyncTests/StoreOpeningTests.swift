import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import Foundation
import Testing

/// DC 2.7 step 1: what opening an account store's readers finds, and that a store this build may not write
/// stays untouched (C24, backbone 3.8).
struct StoreOpeningTests {
    /// A store whose `sync` module a newer build moved to version 2 opens read-only: its rows are readable,
    /// ownership is refused with `schemaTooNew(2)` before anything is written, and the file's SHA-256 is the
    /// same afterwards (C24).
    @Test func newerSchemaOpensReadOnlyWithUnchangedHash() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let room = try RoomId("!kept:example.org")
        let writer = try await fixture.writer()
        let nid = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in try txn.intern(room) }
        await writer.release()
        try RawStore.execute("UPDATE schema_module SET version = 2 WHERE module = 'sync'", on: fixture.store)
        let before = try FileBytes.digest(fixture.store.paths.store)

        // Act
        let outcome = try StoreOpening.openReaders(
            fixture.store, modules: fixture.modules, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)
        let lookup = try await OpenedStore.readers(outcome).read { txn throws(StoreFailure) in try txn.lookup(room) }.value
        let refusal = await #expect(throws: OwnershipFailure.self) {
            _ = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        }
        let after = try FileBytes.digest(fixture.store.paths.store)

        // Assert
        #expect(OpenedStore.summary(outcome) == .readOnly(2))
        #expect(lookup == .interned(nid))
        #expect(refusal == .schemaTooNew(try SchemaVersion(2)))
        #expect(after == before)
    }

    /// A reader floor above this build makes the store unreadable, and no reader is opened.
    @Test func readerFloorAboveTheBuildMakesTheStoreUnreadable() throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        try RawStore.execute("UPDATE schema_module SET min_reader_build = 9000000000 WHERE module = 'search'", on: fixture.store)

        // Act
        let outcome = try StoreOpening.openReaders(
            fixture.store, modules: fixture.modules, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)

        // Assert
        #expect(OpenedStore.summary(outcome) == .unreadable(1))
    }

    /// A store an older build created reports the units of schema work the owner still has to run, while its
    /// readers already serve it; a current store reports `current`.
    @Test func olderStoreIsReadableAndReportsItsPendingSchemaWork() throws {
        // Arrange
        let older = try SchemaFixture(rootURL: try TemporaryFolder.make(), modules: try MigrationScenarioModules.ledgerV1())
        let current = try SchemaFixture.fresh()

        // Act
        let olderOutcome = try StoreOpening.openReaders(
            older.store, modules: try MigrationScenarioModules.ledgerV4(), connections: try ReaderCount(1),
            profile: .host, sealing: older.keys)
        let currentOutcome = try StoreOpening.openReaders(
            current.store, modules: current.modules, connections: try ReaderCount(1), profile: .host, sealing: current.keys)

        // Assert
        #expect(OpenedStore.summary(olderOutcome) == .readable(.behind(pendingUnits: 3)))
        #expect(OpenedStore.summary(currentOutcome) == .readable(.current))
    }

    /// A location without a store is `missing`, and a store whose sealing key is locked is
    /// `sealingKeyUnavailable(.locked)`; neither creates a file.
    @Test func missingStoreAndLockedKeyAreTypedOutcomes() throws {
        // Arrange
        let empty = try SchemaFixture(
            rootURL: try TemporaryFolder.make(), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        let locked = try SchemaFixture.fresh()

        // Act
        let missing = try StoreOpening.openReaders(
            empty.store, modules: empty.modules, connections: try ReaderCount(1), profile: .host, sealing: empty.keys)
        let unavailable = try StoreOpening.openReaders(
            locked.store, modules: locked.modules, connections: try ReaderCount(1), profile: .host, sealing: LockedKeys())

        // Assert
        #expect(OpenedStore.summary(missing) == .missing)
        #expect(OpenedStore.summary(unavailable) == .sealingKeyUnavailable(.locked))
        #expect(!FileManager.default.fileExists(atPath: empty.store.paths.store.path(percentEncoded: false)))
    }
}

/// Equatable views of `StoreOpenOutcome`, whose reader pools are not comparable.
enum OpenedStore {
    /// An outcome without its readers.
    enum Summary: Equatable {
        /// `readable` with its schema state.
        case readable(SchemaState)
        /// `missing`.
        case missing
        /// `readOnly` with the version number.
        case readOnly(Int64)
        /// `unreadable` with the version number.
        case unreadable(Int64)
        /// `corrupt`.
        case corrupt
        /// `sealingKeyUnavailable`.
        case sealingKeyUnavailable(Unavailability)
    }

    /// The summary of `outcome`.
    static func summary(_ outcome: StoreOpenOutcome) -> Summary {
        switch outcome {
        case .readable(_, let state): .readable(state)
        case .missing: .missing
        case .readOnly(_, let version): .readOnly(version.value)
        case .unreadable(let version): .unreadable(version.value)
        case .corrupt: .corrupt
        case .sealingKeyUnavailable(let reason): .sealingKeyUnavailable(reason)
        }
    }

    /// The readers of a readable or read-only outcome.
    static func readers(_ outcome: StoreOpenOutcome) throws -> ReaderPool {
        switch outcome {
        case .readable(let readers, _), .readOnly(let readers, _): return readers
        case .missing, .unreadable, .corrupt, .sealingKeyUnavailable: throw OpenedStoreError.noReaders
        }
    }
}

/// Why an outcome has no readers.
enum OpenedStoreError: Error {
    /// The outcome opened none.
    case noReaders
}

/// A test-only writer that bypasses FabricStore, to put a store into states only another build creates.
enum RawStore {
    /// Runs `sql` on the account store with a plain connection and closes it, which checkpoints the WAL.
    static func execute(_ sql: String, on store: StoreLocation) throws {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute(sql)
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}
