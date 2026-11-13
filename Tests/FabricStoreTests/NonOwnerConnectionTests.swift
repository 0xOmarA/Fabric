import FabricCore
import FabricSQLite
@testable import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// "Exactly one process owns sync and the crypto store; two processes mutating Olm and Megolm state at the same time
/// must be impossible by construction" (REQUIREMENTS "Notifications"): a process that does not own an account can hold
/// only read-only connections on its store, and a read-write connection opens only under the account's held
/// `owner.lock` (backbone 3.2). Both are checked where every store connection opens, `ConnectionOpener`.
@Suite(.scratchDirectory)
struct NonOwnerConnectionTests {
    /// While another lease's writer owns the store, the connections every process may open without ownership (a reader,
    /// as the first page's pool opens them, and an inspection, as the schema checks of the store's opening, the lease
    /// acquirer and the migrator open them) are read-only to SQLite, and a checkpoint through either is refused and
    /// leaves the database file byte-identical. `PRAGMA query_only` alone does not stop a checkpoint, which copies the
    /// log into the database file.
    @Test func connectionsWithoutOwnershipAreReadOnlyAndCannotCheckpoint() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let owner = try await fixture.writer(checkpoints: .manual)
        try await owner.insertProbe(label: "owned elsewhere")
        let file = fixture.store.paths.store
        let before = try FileBytes.digest(file)
        let opener = ConnectionOpener(kind: .accountStore, profile: .app)

        // Act
        let reader = try opener.open(file, as: .reader)
        let inspection = try opener.open(file, as: .inspection)
        defer {
            reader.close()
            inspection.close()
        }
        let readerCheckpoint = Self.checkpoint(reader)
        let inspectionCheckpoint = Self.checkpoint(inspection)
        let after = try FileBytes.digest(file)

        // Assert
        #expect(try reader.fileAccess() == .readOnly)
        #expect(try inspection.fileAccess() == .readOnly)
        #expect(readerCheckpoint == .refused)
        #expect(inspectionCheckpoint == .refused)
        #expect(after == before)
        #expect(try await fixture.labels() == ["owned elsewhere"])
    }

    /// A read-write connection on an account store opens only under that account's `owner.lock` held by this process:
    /// a lock released before the open, another account's lock, the grant of a shared file or of a scratch database,
    /// and a creation grant for a store already in place are each refused before SQLite opens the file, and a writer's
    /// checkpoint grant is refused once the writer released its lease. The store is unchanged by every attempt.
    @Test func readWriteOpensWithoutTheHeldOwnerLockAreRefused() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let other = StoreLocation(root: fixture.root, account: try AccountKey("fedcba9876543210fedcba9876543210"))
        try FileManager.default.createDirectory(at: other.paths.directory, withIntermediateDirectories: true)
        let otherLock = try Self.held(other.paths.ownerLock)
        let released = try Self.held(fixture.store.paths.ownerLock)
        released.release()
        let writer = try await fixture.writer(checkpoints: .manual)
        try await writer.insertProbe(label: "kept")
        let grantOfReleasedWriter = writer.grant
        await writer.release()
        let file = fixture.store.paths.store
        let before = try FileBytes.databaseDigests(file)
        let opener = ConnectionOpener(kind: .accountStore, profile: .agent)

        // Act
        let attempts: [OpenAttempt] = [
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .writer(.owner(fixture.store.paths, released))) },
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .writer(.owner(fixture.store.paths, otherLock))) },
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .writer(.sharedFile)) },
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .writer(.scratch)) },
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .writer(.creation(fixture.store.paths))) },
            Self.attempt { () throws(StoreFailure) in try opener.open(file, as: .checkpoint(grantOfReleasedWriter)) },
        ]
        otherLock.release()

        // Assert
        #expect(attempts == Array(repeating: .refusedWithoutGrant, count: 6))
        #expect(try FileBytes.databaseDigests(file) == before)
        #expect(try await fixture.labels() == ["kept"])
    }

    /// A store renamed into place by its creation has no `-wal` until a writer opens it, and SQLite opens a
    /// write-ahead-log database read-only only beside its log: the readers of a process that does not own it yet (the
    /// app's first page right after sign-in, the agent's before its first acquisition) still open and read it, through
    /// an empty log made beside it, and its database file and log hold the same bytes and frames as before.
    @Test func aStoreWithoutItsLogOpensForReadingUnchanged() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let file = fixture.store.paths.store
        let log = file.path(percentEncoded: false) + "-wal"
        let logBefore = FileManager.default.fileExists(atPath: log)
        let before = try FileBytes.databaseDigests(file)

        // Act
        let opened = try StoreOpening.openReaders(
            fixture.store, modules: fixture.modules, connections: .forRole(.app), profile: .app, sealing: fixture.keys)
        let labels = try await fixture.labels()
        let after = try FileBytes.databaseDigests(file)

        // Assert
        #expect(logBefore == false)
        guard case .readable = opened else {
            Issue.record("the store did not open for reading: \(opened)")
            return
        }
        #expect(labels.isEmpty)
        #expect(FileManager.default.fileExists(atPath: log))
        #expect(after == before)
    }

    /// `owner.lock` at `url` locked by a descriptor of this process.
    private static func held(_ url: URL) throws -> LockDescriptor {
        LockDescriptor(try #require(LockFile.lock(url, wait: .immediate).lockedHandle), path: url.path(percentEncoded: false), holder: .current)
    }

    /// `PRAGMA wal_checkpoint(TRUNCATE)` on `connection`.
    private static func checkpoint(_ connection: SQLiteConnection) -> CheckpointAttempt {
        do {
            try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            return .ran
        } catch {
            return .refused
        }
    }

    /// How an open ended.
    private static func attempt(_ open: () throws(StoreFailure) -> SQLiteConnection) -> OpenAttempt {
        do {
            let connection = try open()
            connection.close()
            return .opened
        } catch .constraint(let name) where name.kind == .storeInvariant {
            return .refusedWithoutGrant
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// What a checkpoint attempt did.
private enum CheckpointAttempt: Equatable {
    /// SQLite ran it.
    case ran
    /// SQLite refused it.
    case refused
}

/// What an open attempt did.
private enum OpenAttempt: Equatable {
    /// The connection opened.
    case opened
    /// The opener refused it for want of a grant.
    case refusedWithoutGrant
    /// It failed otherwise.
    case failed(String)
}
