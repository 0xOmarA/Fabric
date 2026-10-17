import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The pause `enableBackup` takes between two reads of `m.megolm_backup.v1` while it waits for a concurrent winner's
/// key (EI 1.27 "Creating a version"): a commit that leaves another synced copy of the document ends it at once, and
/// without one it ends at its bound on the continuous clock, so the operation reads the server's copy again either way.
@Suite(.scratchDirectory)
struct BackupRowWaiterTests {
    /// The clock never moves; sync stores a changed `m.megolm_backup.v1` while the pause runs: the pause ends.
    @Test(.timeLimit(.minutes(1)))
    func syncedBackupKeyChangeEndsThePauseBeforeItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let clock = ManualClock()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: TimeSource(continuous: clock, suspending: clock))
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{}}"#, in: &txn) }
        let pause = Task { await waiter.awaitSyncedBackupKeyChange(within: .seconds(2)) }
        await clock.waitForSleepers(1)

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try SyncedAccountData.store("m.megolm_backup.v1", #"{"encrypted":{"K":{"iv":"a","ciphertext":"b","mac":"c"}}}"#, in: &txn)
        }
        await pause.value

        // Assert
        #expect(clock.now.offset == .zero)
        #expect(clock.sleepers == 0)
    }

    /// No commit changes the document: the pause ends once its bound passed on the continuous clock.
    @Test(.timeLimit(.minutes(1)))
    func pauseWithoutAChangeEndsAtItsBound() async throws {
        // Arrange
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let clock = ManualClock()
        let waiter = BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: TimeSource(continuous: clock, suspending: clock))
        let pause = Task { await waiter.awaitSyncedBackupKeyChange(within: .seconds(2)) }
        await clock.waitForSleepers(1)

        // Act
        clock.advance(by: .seconds(2))
        await pause.value

        // Assert
        #expect(clock.sleepers == 0)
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
