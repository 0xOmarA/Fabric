import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The fetch-by-ID loader and focused views against a scripted homeserver (DC 7.5, 8.8). The scripted server is
/// a weaker oracle; `PaginationContractTests` loads reply targets and unknown IDs from tuwunel through the fault proxy.
@Suite(.serialized, .scratchDirectory)
struct EventLoaderTests {
    /// Three loads of one ID while its request is held share that request: the first leads it, the two that arrive
    /// meanwhile join its flight (both are parked on it once the manual clock settles), and all three get the event,
    /// stored unplaced; a later load is served from the store, a 404 is remembered, and a later load of the missing ID
    /// answers without a request: two requests in all.
    @Test func loadsArrivingWhileTheRequestIsHeldJoinItAndANotFoundIsRemembered() async throws {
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
        let first = fixture.clock.activity.root("load.first") { await loader.load(target, in: room, trace: .random()) }
        await fixture.server.awaitHeld(.event, count: 1)
        let second = fixture.clock.activity.root("load.second") { await loader.load(target, in: room, trace: .random()) }
        let third = fixture.clock.activity.root("load.third") { await loader.load(target, in: room, trace: .random()) }
        await fixture.clock.settle()
        let joined = await loader.waitingLoads(of: target, in: room)
        let heldRequests = await fixture.server.requests(.event).count
        await fixture.server.release(.event)
        let shared = [await first.value, await second.value, await third.value]
        let again = await loader.load(target, in: room, trace: .random())
        let notFound = await loader.load(missing, in: room, trace: .random())
        let remembered = await loader.load(missing, in: room, trace: .random())
        let requests = await fixture.server.requests(.event).map(\.target)

        // Assert
        guard case .stored(let loaded) = shared[0] else {
            Issue.record("not stored: \(shared[0])")
            return
        }
        #expect(joined == 2)
        #expect(heldRequests == 1)
        #expect(loaded.event == target)
        #expect(loaded.placement == .unplaced)
        #expect(shared.allSatisfy { $0 == shared[0] })
        #expect(again == shared[0])
        #expect(notFound == .notFound)
        #expect(remembered == .notFound)
        #expect(requests.count == 2)
    }

    /// Law 13 (DC 8.8), a cold start: five loads of each of ten events the store lacks and of three the server does
    /// not know, all made while the server holds the room's first two `/event` requests: those two are all that is out
    /// (two per room at once), the other loads wait for a slot or join the flight of their ID, and once the two are
    /// answered every ID is asked for exactly once, thirteen requests in all; the ten answer stored and unplaced, the
    /// three not found. A loader built afresh over the same store, as a relaunched owner builds it, answers all
    /// thirteen from the store without a request: the events are stored, the not-found answers remembered there.
    @Test func coldStartLoadsShareOneRequestPerIdAndARelaunchedLoaderAsksNothing() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "cs", head: 21))
        try await fixture.createRoom()
        let settlement = FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads())
        let loader = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: settlement, time: fixture.time)
        let room = fixture.room.room
        let targets = try (0..<10).map { try fixture.room.eventID($0 + 5) }
        let unknown = try (0..<3).map { try EventId("$csunknown\($0)") }
        let ids = targets + unknown
        await fixture.server.hold(.event, count: 2)

        // Act
        let loads = ids.flatMap { id in
            (0..<5).map { copy in fixture.clock.activity.root("load.\(id.rawValue).\(copy)") { await loader.load(id, in: room, trace: .random()) } }
        }
        await fixture.server.awaitHeld(.event, count: 2)
        await fixture.clock.settle()
        let outWhileHeld = await fixture.server.requests(.event).count
        await fixture.server.release(.event)
        var results: [EventLoad] = []
        for load in loads {
            results.append(await load.value)
        }
        let requests = await fixture.server.requests(.event).map(\.target)
        let relaunched = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: settlement, time: fixture.time)
        var again: [EventLoad] = []
        for id in ids {
            again.append(await relaunched.load(id, in: room, trace: .random()))
        }
        let requestsAfterTheRelaunch = await fixture.server.requests(.event).count

        // Assert
        #expect(outWhileHeld == 2)
        #expect(requests.count == ids.count)
        #expect(Set(requests.compactMap { $0.removingPercentEncoding?.split(separator: "/").last.map(String.init) }) == Set(ids.map(\.rawValue)))
        #expect(results.prefix(50).allSatisfy { if case .stored(let loaded) = $0 { loaded.placement == .unplaced } else { false } })
        #expect(Array(results.suffix(15)) == Array(repeating: .notFound, count: 15))
        #expect(requestsAfterTheRelaunch == ids.count)
        #expect(again.prefix(10).allSatisfy { if case .stored(let loaded) = $0 { loaded.placement == .unplaced } else { false } })
        #expect(Array(again.suffix(3)) == [.notFound, .notFound, .notFound])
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
