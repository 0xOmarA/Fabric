import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Testing

/// The security overview over EI's trust reader and DC's account data (ES 1.8.11; EI 1.23, 1.28): nothing is
/// claimed before the data is loaded, and recovery reads configured once the default key and its description exist.
@MainActor
@Suite(.scratchDirectory)
struct SecurityModelTests {
    /// Before the stream carries a token the overview says "loading" for the identity and "not loaded" for recovery;
    /// once the stream streams and the account data names a described default key, the same model shows recovery
    /// configured without being rebuilt.
    @Test func recoveryIsNotClaimedBeforeAccountDataLoadsAndReadsConfiguredAfter() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { security.statistics.applications == 1 }
        let before = security.overview

        // Act
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityPositionWrite.streaming, NoBindings(), effect: .bookkeeping)
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.default_key", Array(#"{"key":"k1"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.key.k1", Array(#"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 2 }

        // Assert
        #expect(before?.identity == .loading)
        #expect(before?.recovery == .notLoaded)
        #expect(before?.flows == [])
        #expect(security.overview?.recovery == .loaded(.configured))
        await store.release()
    }

    /// The Key backup row's facts come from the store (3.14.12): the stored `m.key_backup` choice and, while Fabric backs
    /// up to a version this Mac trusts, the number of keys still to upload. Three sessions never uploaded to a trusted
    /// version read "backing up, 3 left" under a stored `enabled`; the same store with the choice turned `disabled` reads
    /// not backing up.
    @Test func overviewReadsTheStoredBackupChoiceAndTheKeysLeft() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { security.statistics.applications == 1 }
        let room = try RoomId("!backup:fabric.test")
        let version = try KnownBackupVersion(
            version: try BackupVersion("1"),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))])).encoded())

        // Act
        try await store.write { txn throws(StoreFailure) in
            _ = try txn.intern(room)
            try BackupStateStore.recordRead(.known(version), trust: .signedByMaster, in: &txn)
            try BackupStateStore.setPreference(.enabled, in: &txn)
            try txn.execute(SecurityPlantedSessions.insert, 3, effect: .changes([.keyBackup: [.account]]))
        }
        await frames.run { security.statistics.applications == 2 }
        let backingUp = security.overview?.backup
        try await store.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.disabled, in: &txn) }
        await frames.run { security.statistics.applications == 3 }
        let turnedOff = security.overview?.backup

        // Assert
        #expect(backingUp == KeyBackupFacts(preference: .enabled, activity: .backingUp(remaining: 3)))
        #expect(turnedOff == KeyBackupFacts(preference: .disabled, activity: .notBackingUp))
        await store.release()
    }
}

/// Inbound sessions planted in SQL, never uploaded to any backup (`backed_up_gen` NULL), complete except for a ratchet
/// nothing opens: the backup's eligibility count reads no ratchet.
enum SecurityPlantedSessions: StoreStatement {
    /// The insert.
    case insert

    /// The count.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
        INSERT INTO inbound_megolm
          (session_id, room_nid, sender_curve, sender_user_nid, claimed_ed25519, signing_key, first_index, ratchet, capability,
           provenance, provenance_ref, shared_history, backed_up_gen, row_version)
        SELECT 'planted-' || i, (SELECT room_nid FROM room_ref LIMIT 1), zeroblob(32), 1, zeroblob(32), zeroblob(32), 0, zeroblob(64), 2, 2,
               X'7B7D', 2, NULL, 1
        FROM n
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The overview shown, if loaded.
extension SecurityModel {
    /// The loaded overview.
    var overview: SecurityOverview? {
        if case .loaded(let overview) = content { overview } else { nil }
    }
}

/// The `sync_position` row of a stream with a token, as the final segment of a sync batch writes it.
enum SecurityPositionWrite: StoreStatement {
    /// A streaming position.
    case streaming

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, 's1', 1, x'00')"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One global account-data document, as a sync batch stores it.
enum SecurityAccountDataWrite: StoreStatement {
    /// A global document.
    case global

    /// The type and the content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 1)"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
