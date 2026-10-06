import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The key backup's answer for one session (EI 1.20, 1.27): what `awaitingBackup`, `backupCopyUnusable` and the
/// key-request decision read.
@Suite(.scratchDirectory)
struct KeyBackupStatusTests {
    /// With a usable backup, a room the restore has not reached is `fetchPending`; once the room is restored the
    /// session is `noUsableBackup` (the backup does not hold it), and so is every session while the user disabled
    /// backup.
    @Test func restoreProgressAndPreferenceDecideWhetherAFetchIsPending() async throws {
        // Arrange
        let fixture = try await StatusFixture.make()
        let version = try BackupVersion("1")
        let room = try StatusFixture.room()

        // Act
        let notSeeded = try await fixture.status()
        try await fixture.write { txn throws(StoreFailure) in try RestoreProgressStore.seed(version, in: &txn) }
        let pending = try await fixture.status()
        try await fixture.write { txn throws(StoreFailure) in
            try RestoreProgressStore.record(try txn.intern(room), version: version, imported: 0, rejected: 0, state: .done, in: &txn)
        }
        let restored = try await fixture.status()
        try await fixture.write { txn throws(StoreFailure) in
            try RestoreProgressStore.markRestored(try txn.intern(room), version: version, imported: 0, rejected: 0, in: &txn)
            try BackupStateStore.setPreference(.disabled, in: &txn)
        }
        let disabled = try await fixture.status()

        // Assert
        #expect(notSeeded == .fetchPending)
        #expect(pending == .fetchPending)
        #expect(restored == .noUsableBackup)
        #expect(disabled == .noUsableBackup)
    }

    /// A history share that restores another room before the full restore's first chunk leaves the session's
    /// room for the restore: its session is still `fetchPending`, not `noUsableBackup`.
    @Test func historyShareRestoringAnotherRoomFirstLeavesThisRoomPending() async throws {
        // Arrange
        let fixture = try await StatusFixture.make()
        let version = try BackupVersion("1")
        let shared = try RoomId("!shared:fabric.test")

        // Act
        try await fixture.write { txn throws(StoreFailure) in
            try RestoreProgressStore.markRestored(try txn.intern(shared), version: version, imported: 0, rejected: 0, in: &txn)
        }
        let status = try await fixture.status()

        // Assert
        #expect(status == .fetchPending)
    }

    /// An event of the session recorded as `backupCopyUnusable(decryptionFailed)` makes every later answer for the
    /// session `copyUnusable(decryptionFailed)`, whatever the restore's progress.
    @Test func recordedUnusableCopyIsReportedForTheSession() async throws {
        // Arrange
        let fixture = try await StatusFixture.make()
        let waiting = try EventId("$waiting")
        try await fixture.write { txn throws(StoreFailure) in
            let room = try txn.intern(try StatusFixture.room())
            let event = try txn.intern(waiting, receivedIn: room)
            try txn.execute(UnusableRow.insert, Parameters(event.nid, room, try StatusFixture.session().rawValue), effect: .bookkeeping)
        }

        // Act
        let status = try await fixture.status()

        // Assert
        #expect(status == .copyUnusable(.decryptionFailed))
    }

    /// Without a key that opens the version, no session is pending, even before any restore.
    @Test func versionWithoutHeldKeyHasNoUsableBackup() async throws {
        // Arrange
        let fixture = try await StatusFixture.make(holdingKey: false)

        // Act
        let status = try await fixture.status()

        // Assert
        #expect(status == .noUsableBackup)
    }
}

/// A bound store with a known backup version and, optionally, the key that opens it.
private struct StatusFixture {
    /// The store.
    let bound: BoundStore

    /// The session asked about.
    static func session() throws(StoreFailure) -> FabricCore.MegolmSessionId {
        do {
            return try FabricCore.MegolmSessionId("sessionWaitingForTheBackup")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "session id"))
        }
    }

    /// The room of the session.
    static func room() throws(StoreFailure) -> RoomId {
        try BackupUnitStore.room()
    }

    /// A store whose backup version `1` is known and, when `holdingKey`, opened by a held key.
    static func make(holdingKey: Bool = true) async throws -> StatusFixture {
        let bound = try await CryptoStore.bound()
        let key = try BackupPrivateKey.generate()
        let version = try BackupUnitStore.version("1", publicKey: key.publicKey.base64)
        let material = try PrivateKeyMaterial(key.key.secret)
        let publicKey = key.publicKey.bytes
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            _ = try txn.intern(try room())
            try BackupStateStore.recordRead(.known(version), trust: holdingKey ? .keyMatchesTrustedKey : .untrusted, in: &txn)
            if holdingKey {
                try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: publicKey, source: .userEntry, in: &txn)
            }
        }
        return StatusFixture(bound: bound)
    }

    /// Runs `body` in one write.
    func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        try await CryptoStore.write(bound.writer, body)
    }

    /// The backup's answer for the session, inside a write transaction as the decryption service asks.
    func status() async throws -> BackupForSession {
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try KeyBackupStatus().status(of: try StatusFixture.session(), in: try StatusFixture.room(), txn: txn)
        }.value
    }
}

/// An undecryptable row whose reason is `backupCopyUnusable(decryptionFailed)` (code 6, detail 2).
private enum UnusableRow: StoreStatement {
    /// The insert.
    case insert

    /// Event, room and session.
    typealias Bindings = Parameters<EventNid, RoomNid, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
        VALUES (?1, ?2, ?3, 1, 6, X'02', 4, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
