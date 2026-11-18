import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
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
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames, time: ManualTimeSource().timeSource)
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
    /// up to a version this Mac trusts, the number of keys still to upload. With nothing stored the backup is up to date;
    /// a room key stored as a key-sharing channel stores it (an ordinary session write, nothing else in the commit) wakes
    /// the overview, which then reads one key left; the choice turned `disabled` reads not backing up.
    @Test func overviewReadsTheStoredBackupChoiceAndTheKeysLeft() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames, time: ManualTimeSource().timeSource)
        await frames.run { security.statistics.applications == 1 }
        let version = try KnownBackupVersion(
            version: try BackupVersion("1"),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))])).encoded())
        try await store.write { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(version), trust: .signedByMaster, in: &txn)
            try BackupStateStore.setPreference(.enabled, in: &txn)
        }
        await frames.run { security.statistics.applications == 2 }
        let upToDate = security.overview?.backup
        let interest = store.feed.subscribe(SecurityDefinition(device: own).interest)
        let secrets = try OlmAccountSecrets.generate()

        // Act
        try await store.deliver(
            try Megolm.newOutbound(), in: try RoomId("!backup:example.org"), creator: PresentationStore.alice,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey), secrets: secrets)
        try #require(!interest.drain().isEmpty, "storing a room key must wake the overview")
        await frames.run { security.statistics.applications == 3 }
        let backingUp = security.overview?.backup
        try await store.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.disabled, in: &txn) }
        await frames.run { security.statistics.applications == 4 }
        let turnedOff = security.overview?.backup

        // Assert
        #expect(upToDate == KeyBackupFacts(choice: .enabled, activity: .upToDate))
        #expect(backingUp == KeyBackupFacts(choice: .enabled, activity: .backingUp(remaining: 1)))
        #expect(turnedOff == KeyBackupFacts(choice: .disabled(.thisMac), activity: .notBackingUp))
        await store.release()
    }

    /// Who turned key backup off (3.14.12): while this Mac's own write has not come back with a sync batch (the synced
    /// copy still `enabled: true`) this Mac; once it comes back with this device's mark, this Mac; a synced `enabled:
    /// false` with another device's mark, or with none (a client that writes no mark), another device. Turning backup on
    /// removes the mark.
    @Test func overviewTellsWhoTurnedBackupOff() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames, time: ManualTimeSource().timeSource)
        await frames.run { security.statistics.applications == 1 }
        let mine = KeyBackupWriterMark.marking(["enabled": .bool(false)], .disabled, by: own.device)
        let theirs = KeyBackupWriterMark.marking(["enabled": .bool(false)], .disabled, by: try DeviceId("PHONE"))
        let enabledAgain = KeyBackupWriterMark.marking(mine, .enabled, by: own.device)

        // Act
        try await store.write { txn throws(StoreFailure) in
            try BackupStateStore.setPreference(.disabled, in: &txn)
            try txn.execute(SecurityAccountDataWrite.global, Parameters("m.key_backup", Array(#"{"enabled":true}"#.utf8)), effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 2 }
        let beforeEcho = security.overview?.backup.choice
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityAccountDataUpdate.global, Parameters("m.key_backup", JSONValue.object(mine).encoded()), effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 3 }
        let echoed = security.overview?.backup.choice
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityAccountDataUpdate.global, Parameters("m.key_backup", JSONValue.object(theirs).encoded()), effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 4 }
        let byPhone = security.overview?.backup.choice
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityAccountDataUpdate.global, Parameters("m.key_backup", Array(#"{"enabled":false}"#.utf8)), effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 5 }
        let byAnotherClient = security.overview?.backup.choice

        // Assert
        #expect(beforeEcho == .disabled(.thisMac))
        #expect(echoed == .disabled(.thisMac))
        #expect(byPhone == .disabled(.anotherDevice))
        #expect(byAnotherClient == .disabled(.anotherDevice))
        #expect(enabledAgain == ["enabled": .bool(false)])
        #expect(!KeyBackupWriterMark.isMarked(enabledAgain, by: own.device))
        await store.release()
    }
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

/// Replaces one global account-data document's content, as a later sync batch does.
enum SecurityAccountDataUpdate: StoreStatement {
    /// A global document.
    case global

    /// The type and the content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "UPDATE account_data SET content = ?2 WHERE scope = 1 AND room_nid = -1 AND type = ?1"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
