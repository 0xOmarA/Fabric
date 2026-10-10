import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app's `/sync` requests carry the presence the user chose as `set_presence` (DC 6.3 step 2, 12.1
/// `sync.presence`, `presence.md`): syncing never makes a user who chose to look offline or away appear online.
@Suite(.scratchDirectory)
struct SyncPresenceTests {
    /// A store whose user never chose a presence syncs as `online`.
    @Test func appSyncWithoutAChoiceSetsOnline() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server

        // Act
        _ = try await local.run(observer: LoopObserver(), time: .system) { server.requests.count >= 2 }

        // Assert
        #expect(server.requests.prefix(2).map(\.presence) == [.online, .online])
    }

    /// After the user chose `offline` or `unavailable`, every request of the app's stream, the skeleton and the polls
    /// after it, sends that choice instead of `online`.
    @Test(arguments: [(OwnPresence.offline, SyncSetPresence.offline), (.unavailable, .unavailable)])
    func appSyncSendsTheChosenPresence(_ chosen: OwnPresence, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
        }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server

        // Act
        _ = try await local.run(observer: LoopObserver(), time: .system) { server.requests.count >= 2 }

        // Assert
        #expect(server.requests.prefix(2).map(\.presence) == [expected, expected])
    }
}

/// Writes the user's presence choice as the `sync.setPresence` import leaves it.
private enum PresenceChoiceWrite: StoreStatement {
    /// The one row.
    case insert

    /// The choice.
    typealias Bindings = Parameters<OwnPresence>

    /// The SQL.
    var sql: StaticString { "INSERT INTO presence_outbox (id, desired, revision, sent_revision) VALUES (1, ?1, 1, NULL)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
