import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 2.7 step 1: what opening an account store's readers finds, and that a store this build may not write
/// stays untouched (C24, backbone 3.8).
@Suite(.scratchDirectory)
struct StoreOpeningTests {
    /// A store whose `sync` module a newer build moved one version past `SyncModule.currentVersion` opens
    /// read-only: its rows are readable, ownership is refused with `schemaTooNew` of that version before anything
    /// is written, and the file's SHA-256 is the same afterwards (C24). The version is derived from the current one
    /// so a later schema bump keeps the store newer than this build.
    @Test func newerSchemaOpensReadOnlyWithUnchangedHash() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let room = try RoomId("!kept:example.org")
        let writer = try await fixture.writer()
        let nid = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in try txn.intern(room) }
        await writer.release()
        let newer = try SyncModule.currentVersion.next()
        try RawStore.execute("UPDATE schema_module SET version = \(newer.value) WHERE module = 'sync'", on: fixture.store)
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
        #expect(OpenedStore.summary(outcome) == .readOnly(newer.value))
        #expect(lookup == .interned(nid))
        #expect(refusal == .schemaTooNew(newer))
        #expect(after == before)
    }

    /// A reader floor above this build makes the store unreadable, and no reader is opened; the outcome names the
    /// version the store holds for the refusing module (`search`, at this build's version).
    @Test func readerFloorAboveTheBuildMakesTheStoreUnreadable() throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        try RawStore.execute("UPDATE schema_module SET min_reader_build = 9000000000 WHERE module = 'search'", on: fixture.store)

        // Act
        let outcome = try StoreOpening.openReaders(
            fixture.store, modules: fixture.modules, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)

        // Assert
        #expect(OpenedStore.summary(outcome) == .unreadable(SearchModule.currentVersion.value))
    }

    /// A store an older build created reports the units of schema work the owner still has to run, while its
    /// readers already serve it; a current store reports `current`.
    @Test func olderStoreIsReadableAndReportsItsPendingSchemaWork() throws {
        // Arrange
        let older = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try MigrationScenarioModules.ledgerV1())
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
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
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

    /// A readable store reports the identity its rows hold: `store_meta`'s store ID and commit counter, and the
    /// user and device of `store_identity` with the user resolved through `user_ref` (DC 15).
    @Test func readableStoreCarriesTheIdentityItsRowsHold() throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        try RawStore.execute(
            """
            UPDATE store_meta SET store_id = X'00112233445566778899AABBCCDDEEFF', commit_seq = 41 WHERE id = 1;
            INSERT INTO user_ref (user_nid, user_id) VALUES (7, '@alice:example.org');
            INSERT INTO store_identity (id, user_nid, device_id, created_build) VALUES (1, 7, 'ALICEDEVICE', 1);
            """, on: fixture.store)
        let expected = StoreIdentity(
            storeID: try StoreID(bytes: [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]),
            userId: try UserId("@alice:example.org"), deviceId: try DeviceId("ALICEDEVICE"), commitSeq: try CommitSeq(41))

        // Act
        let outcome = try StoreOpening.openReaders(
            fixture.store, modules: fixture.modules, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)

        // Assert
        #expect(try OpenedStore.identity(outcome) == .written(expected))
        #expect(OpenedStore.summary(outcome) == .readable(.current))
    }

    /// A store whose `store_identity` row is not written yet, and a store an older build created without the
    /// `datacore` tables (four modules still to create), are readable with the identity `notWritten`.
    @Test func storeWithoutAnIdentityRowIsReadableWithIdentityNotWritten() throws {
        // Arrange
        let unbound = try SchemaFixture.fresh()
        let older = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try MigrationScenarioModules.ledgerV1())

        // Act
        let unboundOutcome = try StoreOpening.openReaders(
            unbound.store, modules: unbound.modules, connections: try ReaderCount(1), profile: .host, sealing: unbound.keys)
        let olderOutcome = try StoreOpening.openReaders(
            older.store, modules: try SchemaModuleSet.accountStore([LedgerV1Module.self] + AccountSchema.dataCoreModules),
            connections: try ReaderCount(1), profile: .host, sealing: older.keys)

        // Assert
        #expect(try OpenedStore.identity(unboundOutcome) == .notWritten)
        #expect(try OpenedStore.identity(olderOutcome) == .notWritten)
        #expect(OpenedStore.summary(olderOutcome) == .readable(.behind(pendingUnits: 4)))
    }

    /// An identity row whose `user_nid` names no `user_ref` row is a damaged row, never an unwritten identity.
    @Test func identityRowNamingNoInternedUserIsCorrupt() throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        try RawStore.execute(
            "INSERT INTO store_identity (id, user_nid, device_id, created_build) VALUES (1, 99, 'ORPHANDEVICE', 1)",
            on: fixture.store)

        // Act
        let failure = #expect(throws: StoreFailure.self) {
            _ = try StoreOpening.openReaders(
                fixture.store, modules: fixture.modules, connections: try ReaderCount(1), profile: .host,
                sealing: fixture.keys)
        }

        // Assert
        #expect(failure == .corruptRow(RowLocation(module: .dataCore, column: "user_id", defect: .outOfRange)))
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
        case .readable(let opened): .readable(opened.schema)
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
        case .readable(let opened): return opened.readers
        case .readOnly(let readers, _): return readers
        case .missing, .unreadable, .corrupt, .sealingKeyUnavailable: throw OpenedStoreError.noReaders
        }
    }

    /// The identity of a readable outcome.
    static func identity(_ outcome: StoreOpenOutcome) throws -> StoreIdentityState {
        switch outcome {
        case .readable(let opened): return opened.identity
        case .missing, .readOnly, .unreadable, .corrupt, .sealingKeyUnavailable: throw OpenedStoreError.notReadable
        }
    }
}

/// Why an outcome has no readers.
enum OpenedStoreError: Error {
    /// The outcome opened none.
    case noReaders
    /// The outcome is not `readable`, so it carries no identity.
    case notReadable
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
