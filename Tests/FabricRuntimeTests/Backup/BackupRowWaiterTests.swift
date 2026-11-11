import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The pause `enableBackup` takes between two reads of `m.megolm_backup.v1` while it waits for a concurrent winner's
/// key (EI 1.27 "Creating a version"): a commit that leaves another synced copy of the document ends it at once, and
/// without one it ends at its bound on the continuous clock, so the operation reads the server's copy again either way.
/// Commits that leave the document as it was (other account data, the same content stored again) are weighed and the
/// pause keeps going: a pause each of them cut short would spend the 15 reads in a few seconds of ordinary sync.
/// The wait on a version's full restore (`resetBackup` restoring first) ends once the store stops knowing that version
/// as current, which nothing would ever fetch the pending rooms of; the wait on the upload to a version (`resetBackup`'s
/// upload drain) ends, naming why, once nothing would upload the waiting sessions to it.
@Suite(.scratchDirectory)
struct BackupRowWaiterTests {
    /// Version 1 is the store's current version, this device holds its key and two sessions wait for upload to it, so the
    /// wait on that upload runs; then `stop` happens: the user turns backup off on another device, or a version read
    /// records version 2. The upload job uploads nothing to version 1 any more, so the wait ends naming why, with both
    /// sessions still waiting, before the clock moved.
    @Test(arguments: UploadStop.allCases)
    func uploadWaitEndsNamingWhyNothingUploadsTheWaitingSessions(_ stop: UploadStop) async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: time.timeSource)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: bound.fixture.store.account)
        let key = try BackupPrivateKey.generate()
        let material = try PrivateKeyMaterial(key.key.secret)
        let publicKey = key.publicKey.bytes
        let first = try BackupUnitStore.version("1", publicKey: key.publicKey.base64)
        let second = try BackupUnitStore.version("2", publicKey: try BackupPrivateKey.generate().publicKey.base64)
        let firstID = try BackupVersionID("1")
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: publicKey, source: .generatedHere, in: &txn)
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            try BackupUnitStore.plant(sessions: 2, uploadedTo: nil, in: &txn)
        }
        let record = UploadWaitRecord()
        let wait = time.activity.root("test.uploadWait") {
            record.end(await waiter.awaitUploadDrain(to: firstID, own: own))
        }
        await time.settle()
        let whileUploading = record.ended

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            switch stop {
            case .backupTurnedOff: try BackupStateStore.setPreference(.disabled, in: &txn)
            case .versionReplaced: try BackupStateStore.recordRead(.known(second), trust: .untrusted, in: &txn)
            }
        }
        await time.settle()
        let afterTheStop = record.ended
        wait.cancel()
        await wait.value

        // Assert
        let waiting = try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try BackupProgressRows.eligibleSessions(in: snapshot)
        }
        #expect(whileUploading == nil)
        #expect(afterTheStop == stop.end)
        #expect(waiting == 2)
        #expect(time.continuous.now.offset == .zero)
    }

    /// The store knows a room, version 1 is its current version and the room is pending in version 1's restore, so the
    /// wait on that restore runs; a version read then records version 2. The restore job restores only the current
    /// version, so the wait ends `versionNotCurrent` with the room still pending, before the clock moved.
    @Test
    func restoreWaitEndsNamingTheVersionNoLongerCurrentOnceAnotherIsRecorded() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: time.timeSource)
        let old = try BackupVersion("1")
        let oldID = try BackupVersionID("1")
        let first = try KnownBackupVersion(version: old, rawAuthData: Array(#"{"public_key":"b2xkIHZlcnNpb24ga2V5"}"#.utf8))
        let second = try KnownBackupVersion(version: try BackupVersion("2"), rawAuthData: Array(#"{"public_key":"bmV3IHZlcnNpb24ga2V5"}"#.utf8))
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            _ = try txn.intern(try BackupUnitStore.room())
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            try RestoreProgressStore.seed(old, in: &txn)
        }
        let record = RestoreWaitRecord()
        let wait = time.activity.root("test.restoreWait") {
            record.end(await waiter.awaitRestore(of: oldID))
        }
        await time.settle()
        let whilePending = record.ended

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(second), trust: .untrusted, in: &txn)
        }
        await time.settle()
        let afterTheRead = record.ended
        wait.cancel()
        await wait.value

        // Assert
        let rows = try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try RestoreProgressStore.summary(old, in: snapshot)
        }
        #expect(whilePending == nil)
        #expect(afterTheRead == .versionNotCurrent)
        #expect(rows == RestoreSummary(pending: 1, done: 0, failed: 0, imported: 0, rejected: 0))
        #expect(time.continuous.now.offset == .zero)
    }

    /// The clock never moves; sync stores a changed `m.megolm_backup.v1` while the pause runs: the pause ends.
    @Test
    func syncedBackupKeyChangeEndsThePauseBeforeItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let record = BackupKeyPauseRecord()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: time.timeSource)
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{}}"#, in: &txn) }
        let pause = time.activity.root("test.pause") {
            await waiter.awaitSyncedBackupKeyChange(within: .seconds(2))
            record.add(.ended)
        }
        await time.settle()

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{"K":{"iv":"a","ciphertext":"b","mac":"c"}}}"#, in: &txn)
        }
        await time.settle()
        let afterTheChange = BackupKeyPauseSnapshot(events: record.events, sleepers: time.sleeperCount)
        pause.cancel()
        await pause.value

        // Assert
        #expect(afterTheChange == BackupKeyPauseSnapshot(events: [.ended], sleepers: 0))
        #expect(time.continuous.now.offset == .zero)
    }

    /// No commit changes the document: the pause ends once its bound passed on the continuous clock.
    @Test
    func pauseWithoutAChangeEndsAtItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let record = BackupKeyPauseRecord()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: time.timeSource)
        let pause = time.activity.root("test.pause") {
            await waiter.awaitSyncedBackupKeyChange(within: .seconds(2))
            record.add(.ended)
        }
        await time.settle()
        let beforeTheBound = BackupKeyPauseSnapshot(events: record.events, sleepers: time.sleeperCount)

        // Act
        await time.advance(by: .seconds(2))
        let atTheBound = BackupKeyPauseSnapshot(events: record.events, sleepers: time.sleeperCount)
        pause.cancel()
        await pause.value

        // Assert
        #expect(beforeTheBound == BackupKeyPauseSnapshot(events: [], sleepers: 1))
        #expect(atTheBound == BackupKeyPauseSnapshot(events: [.ended], sleepers: 0))
    }

    /// Sync stores `m.direct` twice while the pause runs: each commit is weighed, neither ends the pause, and it ends
    /// only once the clock reaches its bound.
    @Test
    func commitsToAnotherAccountDataTypeLeaveThePauseRunningToItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let record = BackupKeyPauseRecord()
        let waiter = BackupRowWaiter(
            readers: try bound.fixture.readers(), feed: feed, time: time.timeSource,
            looks: { record.add(.looked($0)) })
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{}}"#, in: &txn) }
        let pause = time.activity.root("test.pause") {
            await waiter.awaitSyncedBackupKeyChange(within: .seconds(2))
            record.add(.ended)
        }
        await time.settle()

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.direct", #"{"@a:x":["!r:x"]}"#, in: &txn) }
        await record.waitForLooksOrEnd(1)
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.direct", #"{"@b:x":["!s:x"]}"#, in: &txn) }
        await record.waitForLooksOrEnd(2)
        let whileRunning = BackupKeyPauseSnapshot(events: record.events, sleepers: time.sleeperCount)
        await time.advance(by: .seconds(2))
        await pause.value

        // Assert
        #expect(whileRunning == BackupKeyPauseSnapshot(events: [.looked(.unchanged), .looked(.unchanged)], sleepers: 1))
        #expect(record.events == [.looked(.unchanged), .looked(.unchanged), .ended])
        #expect(time.sleeperCount == 0)
    }

    /// Sync stores the same `m.megolm_backup.v1` content twice while the pause runs: the copy is the one the pause
    /// began with, so neither commit ends it, and it ends only once the clock reaches its bound.
    @Test
    func storingTheSameBackupKeyAgainLeavesThePauseRunningToItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let record = BackupKeyPauseRecord()
        let waiter = BackupRowWaiter(
            readers: try bound.fixture.readers(), feed: feed, time: time.timeSource,
            looks: { record.add(.looked($0)) })
        let held = #"{"encrypted":{"K":{"iv":"a","ciphertext":"b","mac":"c"}}}"#
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", held, in: &txn) }
        let pause = time.activity.root("test.pause") {
            await waiter.awaitSyncedBackupKeyChange(within: .seconds(2))
            record.add(.ended)
        }
        await time.settle()

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", held, in: &txn) }
        await record.waitForLooksOrEnd(1)
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", held, in: &txn) }
        await record.waitForLooksOrEnd(2)
        let whileRunning = BackupKeyPauseSnapshot(events: record.events, sleepers: time.sleeperCount)
        await time.advance(by: .seconds(2))
        await pause.value

        // Assert
        #expect(whileRunning == BackupKeyPauseSnapshot(events: [.looked(.unchanged), .looked(.unchanged)], sleepers: 1))
        #expect(record.events == [.looked(.unchanged), .looked(.unchanged), .ended])
        #expect(time.sleeperCount == 0)
    }

    /// Sync stores `m.direct` and then a changed `m.megolm_backup.v1`: the first commit leaves the pause running and the
    /// second ends it before the clock moved.
    @Test
    func changedBackupKeyAfterAnUnrelatedCommitEndsThePause() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let time = ManualTimeSource()
        let record = BackupKeyPauseRecord()
        let waiter = BackupRowWaiter(
            readers: try bound.fixture.readers(), feed: feed, time: time.timeSource,
            looks: { record.add(.looked($0)) })
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{}}"#, in: &txn) }
        let pause = time.activity.root("test.pause") {
            await waiter.awaitSyncedBackupKeyChange(within: .seconds(2))
            record.add(.ended)
        }
        await time.settle()

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.direct", #"{"@a:x":["!r:x"]}"#, in: &txn) }
        await record.waitForLooksOrEnd(1)
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{"K":{"iv":"a","ciphertext":"b","mac":"c"}}}"#, in: &txn)
        }
        await time.settle()
        let events = record.events
        let sleepersAfterTheChange = time.sleeperCount
        pause.cancel()
        await pause.value

        // Assert
        #expect(events == [.looked(.unchanged), .looked(.changed), .ended])
        #expect(time.continuous.now.offset == .zero)
        #expect(sleepersAfterTheChange == 0)
    }
}

/// What stops the upload job from uploading the waiting sessions to the version a wait is on.
enum UploadStop: CaseIterable, Sendable {
    /// The user turns backup off (`backup_state.preference` `disabled`, as sync records another device's `m.key_backup`).
    case backupTurnedOff
    /// A version read records another version as current.
    case versionReplaced

    /// How the wait ends then.
    var end: UploadWaitEnd {
        switch self {
        case .backupTurnedOff: .paused(.disabledByPreference)
        case .versionReplaced: .versionNotCurrent
        }
    }
}

/// How an upload wait under test ended, once it did.
final class UploadWaitRecord: Sendable {
    /// The end, once the wait returned.
    private let stored = Mutex<UploadWaitEnd?>(nil)

    /// Records how the wait ended.
    func end(_ end: UploadWaitEnd) {
        stored.withLock { $0 = end }
    }

    /// The end so far, `nil` while the wait runs.
    var ended: UploadWaitEnd? {
        stored.withLock { $0 }
    }
}

/// How a restore wait under test ended, once it did.
final class RestoreWaitRecord: Sendable {
    /// The end, once the wait returned.
    private let stored = Mutex<RestoreWaitEnd?>(nil)

    /// Records how the wait ended.
    func end(_ end: RestoreWaitEnd) {
        stored.withLock { $0 = end }
    }

    /// The end so far, `nil` while the wait runs.
    var ended: RestoreWaitEnd? {
        stored.withLock { $0 }
    }
}

/// What a pause under test reported, in order: the verdict of every re-read, then its end.
enum BackupKeyPauseEvent: Hashable, Sendable {
    /// A re-read after a commit decided `look`.
    case looked(SyncedBackupKeyLook)
    /// `awaitSyncedBackupKeyChange` returned.
    case ended
}

/// The pause's events and the clock's parked sleepers at one moment, compared as one value.
struct BackupKeyPauseSnapshot: Hashable {
    /// The events so far.
    let events: [BackupKeyPauseEvent]
    /// The sleepers parked on the manual clock.
    let sleepers: Int
}

/// The events of one pause with a signal per event, so a test waits for a re-read to be weighed instead of sleeping.
final class BackupKeyPauseRecord: Sendable {
    /// The events so far.
    private let log = Mutex<[BackupKeyPauseEvent]>([])
    /// Woken after every event.
    private let signal = WakeSignal()

    /// The events so far, in order.
    var events: [BackupKeyPauseEvent] {
        log.withLock { $0 }
    }

    /// Appends `event` and wakes the waiting test.
    func add(_ event: BackupKeyPauseEvent) {
        log.withLock { $0.append(event) }
        signal.notify()
    }

    /// Returns once `count` re-reads were reported or the pause ended, whichever comes first; a pause that ended
    /// early never reports the later re-reads, so the test cannot hang on it.
    func waitForLooksOrEnd(_ count: Int) async {
        while !Task.isCancelled {
            let generation = signal.generation
            let seen = events
            if seen.contains(.ended) || seen.count >= count {
                return
            }
            await signal.wait(since: generation)
        }
    }
}

/// Global account data as sync stores it: DC's `account_data` row and an account-data change at the account scope.
enum SyncedAccountData: StoreStatement {
    /// Upserts one global document.
    case upsert

    /// The type and the content bytes.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 0)
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content
        """
    }

    /// `e2ee`, writing DC's table as the test's stand-in for sync.
    var module: SchemaModuleID { .e2ee }

    /// Stores `content` as the global document `type`.
    static func store(_ type: String, _ content: String, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SyncedAccountData.upsert, Parameters(type, Array(content.utf8)), effect: .changes([.accountData: [.account]]))
    }
}
