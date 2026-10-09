import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The fetch-by-ID loader and focused views against a scripted homeserver (DC 7.5, 8.8). The scripted server is
/// a weaker oracle; `FetchIntegrationTests` runs the same loads against tuwunel through the fault proxy.
@Suite(.serialized, .scratchDirectory)
struct EventLoaderTests {
    /// Concurrent loads of one ID share one request; a found event is stored unplaced; a 404 is remembered, so
    /// later loads answer without a request; a stored event is served from the store.
    @Test func concurrentLoadsShareOneRequestAndNegativeCacheAnswers() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "el", head: 21))
        try await fixture.createRoom()
        let loader = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)
        let room = fixture.room.room
        let target = try fixture.room.eventID(7)
        let missing = try EventId("$elmissing")
        await fixture.server.hold(.event)

        // Act
        async let first = loader.load(target, in: room, trace: .random())
        try await waitUntil { await fixture.server.waiting(.event) == 1 }
        async let second = loader.load(target, in: room, trace: .random())
        async let third = loader.load(target, in: room, trace: .random())
        try await waitUntil { await loader.waitingLoads(of: target, in: room) == 2 }
        await fixture.server.release(.event)
        let shared = await [first, second, third]
        let again = await loader.load(target, in: room, trace: .random())
        let notFound = await loader.load(missing, in: room, trace: .random())
        let remembered = await loader.load(missing, in: room, trace: .random())
        let requests = await fixture.server.requests(.event).map(\.target)

        // Assert
        guard case .stored(let loaded) = shared[0] else {
            Issue.record("not stored: \(shared[0])")
            return
        }
        #expect(loaded.event == target)
        #expect(loaded.placement == .unplaced)
        #expect(shared.allSatisfy { $0 == shared[0] })
        #expect(again == shared[0])
        #expect(notFound == .notFound)
        #expect(remembered == .notFound)
        #expect(requests.count == 2)
    }

    /// DC 7.5: a permalink to an event the store lacks becomes an island around it, bounded by gaps; opening it
    /// again is served from the store without a request; paging forward through the island's newer gap reaches
    /// main and folds the island into it.
    @Test func permalinkIslandIsServedAgainWithoutRequestAndFoldsIntoMain() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "pl", head: 61))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let focus = try fixture.room.eventID(20)
        let room = fixture.room.room

        // Act
        let opened = await fixture.controller.paginate(.focus(room, focus))
        let reopened = await fixture.controller.paginate(.focus(room, focus))
        let island = try await fixture.shape()
        let newerGap = try #require(island.gaps.first { $0.sequence == 1 && $0.gap.forward != nil }?.id)
        let forward = await fixture.controller.paginate(.visibleGap(newerGap, targetVisibleItems: try VisibleItemTarget(100)))
        let folded = try await fixture.shape()

        // Assert
        guard case .focused(.placed(let placement)) = opened else {
            Issue.record("not placed: \(opened)")
            return
        }
        #expect(placement.role == .island)
        #expect(reopened == opened)
        #expect(await fixture.server.requests(.context).count == 1)
        #expect(island.shape.islands == [[.gap(ShapeGap(backward: 10, forward: nil, cause: .islandEdge))] + (10...30).map(ShapeItem.event) + [.gap(ShapeGap(backward: nil, forward: 31, cause: .islandEdge))]])
        guard case .paged(let report) = forward else {
            Issue.record("not paged: \(forward)")
            return
        }
        #expect(report.stop == .gapClosed)
        #expect(folded.shape.islands.isEmpty)
        #expect(folded.shape.main.compactMap(\.event) == Array(10...60))
    }
}
