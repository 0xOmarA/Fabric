import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The engine starts a kind's due intents in the kind's own order when they compete for remote slots (DC 5.2,
/// CR-W0-12): the order `sync.notificationGapFill` needs so that two-member rooms are filled first however late
/// their fills were created (PN-S48, DC 7.4). Each engine here admits one independent remote step at a time, so
/// the fake server's room list is exactly the start order. The engines run on a manual clock and are read once quiescent.
@Suite(.scratchDirectory) struct StartOrderTests {
    /// Six intents created a to f, ranked f to a by their kind, start f to a.
    @Test func rankedKindStartsItsIntentsInItsOrderNotCreationOrder() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let board = RankingBoard()
        let engine = try await SerialIndependentEngine.make(fixture, server: server, board: board)
        var created: [IntentID] = []
        for key in ["a", "b", "c", "d", "e", "f"] {
            created.append(try await engine.insert(newIntent(RankedFetchKind.self, KeyPayload(key: key))))
        }
        board.rank(created.reversed())

        let running = engine.engine()

        // Act
        _ = try await running.runUntilQuiescent()
        let rooms = await server.rooms
        let rows = try await engine.owner.allIntents()
        await running.stop()

        // Assert
        #expect(rooms == ["f", "e", "d", "c", "b", "a"])
        #expect(rows.isEmpty)
    }

    /// A ranking kind's intents are reordered only among the places they hold in creation order at each reconcile:
    /// the other kind's first intent keeps its place ahead of the top-ranked one, an intent the ranking leaves out
    /// keeps creation order ahead of the ranked ones, and once the ranked kind holds the earliest remaining place
    /// (`ranked-second` was created before `other-2`) its next-ranked intent takes it.
    @Test func rankingNeverMovesAnotherKindAndUnrankedIntentsLead() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let board = RankingBoard()
        let engine = try await SerialIndependentEngine.make(fixture, server: server, board: board)
        _ = try await engine.insert(newIntent(UnrankedFetchKind.self, KeyPayload(key: "other-1")))
        let first = try await engine.insert(newIntent(RankedFetchKind.self, KeyPayload(key: "ranked-second")))
        _ = try await engine.insert(newIntent(RankedFetchKind.self, KeyPayload(key: "unranked")))
        _ = try await engine.insert(newIntent(UnrankedFetchKind.self, KeyPayload(key: "other-2")))
        let last = try await engine.insert(newIntent(RankedFetchKind.self, KeyPayload(key: "ranked-first")))
        board.rank([last, first])

        let running = engine.engine()

        // Act
        _ = try await running.runUntilQuiescent()
        let rooms = await server.rooms
        let rows = try await engine.owner.allIntents()
        await running.stop()

        // Assert
        #expect(rooms == ["other-1", "unranked", "ranked-first", "ranked-second", "other-2"])
        #expect(rows.isEmpty)
    }
}

/// An engine over the test kinds, `RankedFetchKind` and `UnrankedFetchKind` that admits one independent remote step at a time.
struct SerialIndependentEngine {
    /// The owner.
    let owner: Owner
    /// The kinds.
    let kinds: IntentKindRegistry
    /// The test's clocks.
    let time: ManualTimeSource

    /// An engine over `fixture`'s owner.
    static func make(_ fixture: WorkFixture, server: FakeServer, board: RankingBoard) async throws -> SerialIndependentEngine {
        var kinds = try TestRegistry.kinds(server: server)
        let fetch = RankedFetchKind(server: server, board: board)
        try kinds.register(fetch)
        try kinds.register(UnrankedFetchKind(fetch: fetch))
        return SerialIndependentEngine(owner: try await fixture.owner(), kinds: kinds, time: ManualTimeSource())
    }

    /// Inserts an intent in its own transaction and returns its ID.
    func insert<Kind: IntentKind>(_ new: NewIntent<Kind>) async throws -> IntentID {
        let creator = IntentCreator(kinds: kinds)
        _ = try await owner.write { txn throws(StoreFailure) in try creator.insert(new, in: &txn) }
        return new.id
    }

    /// The engine with one independent slot, not started.
    func engine() -> IntentEngine {
        IntentEngine(
            writer: owner.writer, readers: owner.readers, feed: owner.feed, kinds: kinds, conditions: TestConditions(),
            time: time.timeSource, jitter: .none, limits: RemoteStepLimits(total: 8, roomLanes: 6, independent: 1, maintenance: 1))
    }
}
