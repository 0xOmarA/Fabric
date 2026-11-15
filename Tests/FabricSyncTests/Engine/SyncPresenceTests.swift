import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app's `/sync` requests carry the presence the user chose as `set_presence` (DC 6.3 step 2, 12.1
/// `sync.presence`, `presence.md`): syncing never makes a user who chose to look offline or away appear online, and
/// without such a choice the app says `online` only while the person is at the Mac, `unavailable` once they have been
/// idle for ten minutes (`PresenceAttendance`). The agent's requests never carry `online` (BB 2.6, DC 6.5): it syncs
/// while nobody uses Fabric, so it says `unavailable` for a person who shows when they are online and `offline` for one
/// who does not.
@Suite(.scratchDirectory)
struct SyncPresenceTests {
    /// A store whose user never chose a presence syncs as `online`.
    @Test func appSyncWithoutAChoiceSetsOnline() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server

        // Act
        try await local.apply(through: "s1")

        // Assert
        #expect(server.requests.map(\.presence) == [.online, .online])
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
        let server = local.server

        // Act
        try await local.apply(through: "s1")

        // Assert
        #expect(server.requests.map(\.presence) == [expected, expected])
    }

    /// A bootstrap chunk sends the same `set_presence` as the app's stream: `online` without a choice, else the
    /// choice. tuwunel sets the requesting device's presence from every `/sync` (F-PN9), so a chunk that sent a fixed
    /// `offline` turned a user who chose `online` or `unavailable` offline until the next poll.
    @Test(arguments: [(OwnPresence?.none, SyncSetPresence.online), (.online, .online), (.unavailable, .unavailable), (.offline, .offline)])
    func bootstrapChunkSendsThePresenceOfTheAppStream(_ chosen: OwnPresence?, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.apply(through: "s1")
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

    /// The agent's stream, the skeleton and the polls after it, says `unavailable` for a person who shows when they are
    /// online (Fabric running in the background with nobody using it is away, never online) and their choice otherwise.
    @Test(arguments: [
        (OwnPresence?.none, SyncSetPresence.unavailable), (.online, .unavailable), (.unavailable, .unavailable), (.offline, .offline),
    ])
    func agentSyncSaysAwayNeverOnline(_ chosen: OwnPresence?, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        if let chosen {
            try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
            }
        }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server

        // Act
        try await local.apply(through: "s1", role: .agent)

        // Assert
        #expect(server.requests.map(\.presence) == [expected, expected])
    }

    /// An agent's bootstrap chunk says what the agent's stream says: tuwunel sets the requesting device's presence from
    /// every `/sync` (F-PN9), so a chunk that passed on `online` would make the person look present during the agent's
    /// bootstrap.
    @Test(arguments: [
        (OwnPresence?.none, SyncSetPresence.unavailable), (.online, .unavailable), (.unavailable, .unavailable), (.offline, .offline),
    ])
    func agentBootstrapChunkSaysAwayNeverOnline(_ chosen: OwnPresence?, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.apply(through: "s1")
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
        #expect(local.server.chunkPresences == [expected])
    }

    /// Without a choice, the app's stream says `online` while the last input is under ten minutes old and
    /// `unavailable` from ten minutes on, so a Mac left untouched does not keep the person online; a chosen `offline`
    /// stays `offline` whatever the idle time, and the agent never says `online`.
    @Test(arguments: [
        (SyncRole.app, OwnPresence?.none, Duration.seconds(599), SyncSetPresence.online), (.app, .none, .seconds(600), .unavailable),
        (.app, .online, .seconds(3_600), .unavailable), (.app, .offline, .seconds(3_600), .offline), (.app, .offline, .zero, .offline),
        (.agent, .none, .zero, .unavailable), (.agent, .offline, .zero, .offline),
    ])
    func appSyncSaysUnavailableOnceThePersonIsIdle(_ role: SyncRole, _ chosen: OwnPresence?, _ idle: Duration, _ expected: SyncSetPresence) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        if let chosen {
            try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try txn.execute(PresenceChoiceWrite.insert, Parameters(chosen), effect: .bookkeeping)
            }
        }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let server = local.server
        let parts = local.parts(role: role, attendance: PresenceAttendance(input: FixedIdle(idle: idle)))

        // Act
        _ = try await local.start(parts).stop(whenParkedFrom: "s1", sleeps: .fail)

        // Assert
        #expect(server.requests.map(\.presence) == [expected, expected])
    }

    /// A bootstrap chunk of an idle person's app says `unavailable`, as the stream it runs beside.
    @Test func bootstrapChunkOfAnIdlePersonSaysUnavailable() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in SyntheticSync.room(room, state: Self.state(of: room), timeline: []) }
        let parts = local.parts(attendance: PresenceAttendance(input: FixedIdle(idle: .seconds(600))))

        // Act
        let report = try await BootstrapJob(parts: parts, stop: SyncStopSwitch()).drain()

        // Assert
        #expect(report.rooms == 1)
        #expect(local.server.chunkPresences == [.unavailable])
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

/// A session whose last input was `idle` ago, at every reading.
private struct FixedIdle: InputIdleSource {
    /// The idle time.
    let idle: Duration

    /// `idle`.
    func idleNow() -> Duration {
        idle
    }
}
