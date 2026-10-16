import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app's `/sync` requests carry the presence the user chose as `set_presence` (DC 6.3 step 2, 12.1
/// `sync.presence`, `presence.md`): syncing never makes a user who chose to look offline or away appear online. The
/// agent's requests always carry `offline` (BB 2.6, DC 6.5): it syncs while the user is away from the app, so its
/// syncing never makes the user look online or away, whatever they chose.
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

    /// A bootstrap chunk sends the same `set_presence` as the app's stream: `online` without a choice, else the
    /// choice. tuwunel sets the requesting device's presence from every `/sync` (F-PN9), so a chunk that sent a fixed
    /// `offline` turned a user who chose `online` or `unavailable` offline until the next poll.
    @Test(arguments: [(OwnPresence?.none, SyncSetPresence.online), (.online, .online), (.unavailable, .unavailable), (.offline, .offline)])
    func bootstrapChunkSendsThePresenceOfTheAppStream(_ chosen: OwnPresence?, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.sync { snapshot throws(StoreFailure) in try BootstrapPlanStore.pending(limit: 1, in: snapshot).isEmpty == false }
        if let chosen {
            try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
            }
        }
        local.server.answerOtherChunks { room in SyntheticSync.room(room, state: Self.state(of: room), timeline: []) }

        // Act
        let report = try await BootstrapJob(parts: local.parts(), stop: SyncStopSwitch()).drain()

        // Assert
        #expect(report.rooms == 1)
        #expect(local.server.chunkPresences == [expected])
    }

    /// The agent's stream, the skeleton and the polls after it, sends `offline` whatever the user chose: a choice of
    /// `online` or `unavailable` that the agent passed on would make the user look present while the app is closed.
    @Test(arguments: [OwnPresence?.none, .online, .unavailable])
    func agentSyncSendsOfflineWhateverTheChoice(_ chosen: OwnPresence?) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        if let chosen {
            try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
            }
        }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server

        // Act
        _ = try await local.run(role: .agent, observer: LoopObserver(), time: .system) { server.requests.count >= 2 }

        // Assert
        #expect(server.requests.prefix(2).map(\.presence) == [.offline, .offline])
    }

    /// An agent's bootstrap chunk sends `offline` like the agent's stream, whatever the user chose: tuwunel sets the
    /// requesting device's presence from every `/sync` (F-PN9), so a chunk that passed on `online` or `unavailable`
    /// would make the user look present during the agent's bootstrap.
    @Test(arguments: [OwnPresence?.none, .online, .unavailable])
    func agentBootstrapChunkSendsOfflineWhateverTheChoice(_ chosen: OwnPresence?) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.sync { snapshot throws(StoreFailure) in try BootstrapPlanStore.pending(limit: 1, in: snapshot).isEmpty == false }
        if let chosen {
            try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
            }
        }
        local.server.answerOtherChunks { room in SyntheticSync.room(room, state: Self.state(of: room), timeline: []) }

        // Act
        let report = try await BootstrapJob(parts: local.parts(role: .agent), stop: SyncStopSwitch()).drain()

        // Assert
        #expect(report.rooms == 1)
        #expect(local.server.chunkPresences == [.offline])
    }

    /// The room the skeleton reports, whose chunk the bootstrap then fetches.
    private static let room = "!presence:example.org"

    /// The skeleton's one joined room.
    private static func skeletonRoom() -> String {
        SyntheticSync.room(room, state: state(of: room), timeline: [])
    }

    /// The state of a room the account's user created and joined.
    private static func state(of room: String) -> [String] {
        SyntheticSync.baseState(room: room, creator: LocalEngine.me.rawValue, encrypted: false)
            + [SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue)]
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
