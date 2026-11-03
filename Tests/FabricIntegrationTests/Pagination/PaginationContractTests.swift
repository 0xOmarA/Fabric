import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What Fabric's pagination, focus, thread list and fetch by ID depend on in tuwunel's answers (DC 7.4, 7.5, 8.5, 8.8):
/// the order `/messages` pages to a room's start, how `/context` splits an island around its event, the page size and
/// `next_batch` of `/threads`, and the shapes `/event` answers for a known and an unknown event.
///
/// Every test reads the seeded pagination history (`PaginationHistory`): one tuwunel per test process started from a
/// clone of the machine's seeded database, shared by the suite's tests, which act as its Alice and only read. Each test
/// has its own store and its own proxy listener, so its request counts are its own. The logic these depend on is proven
/// against scripted servers in FabricSyncTests (`PaginationControllerTests`, `NotificationGapFillTests`,
/// `EventLoaderTests`, `ThreadPaginationTests`); the oracle here is tuwunel's own `/messages`, `/state` and `/threads`
/// read as Alice straight from the server.
@Suite(.scratchDirectory)
struct PaginationContractTests {
    /// C23 (DC 7.4: pagination never writes current state): the history room's 500 events hold 400 state events
    /// (names, topics, power levels, Carol's joins and leaves) that later state supersedes. Alice syncs to the live end
    /// with a timeline of 10 (so at least 390 of them are reachable only through history), then pages the whole history
    /// back through the pagination controller. Her live state (the state map and every row derived from it) is the same
    /// before and after and equals tuwunel's `/state`; every historical state event is placed in main, which then holds
    /// the server's order with no gap.
    @Test func backPaginationOfTheSeededStateHistoryToItsStartLeavesTheLiveStateAndMatchesTuwunelsOrder() async throws {
        try await SeededHistoryFixture.with { fixture in
            // Arrange
            let room = fixture.manifest.history.room
            let historical = fixture.manifest.history.stateEvents.map(\.rawValue)
            try await fixture.syncer.sync(limit: 10)
            let before = try await fixture.liveStateDigest(of: room)
            let unpaged = try await fixture.storedOrder(of: room)

            // Act
            let pages = try await fixture.paginateToRoomStart(room, rounds: 20)
            let after = try await fixture.liveStateDigest(of: room)
            let order = try await fixture.storedOrder(of: room)
            let serverState = try await fixture.serverState(of: room)
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(historical.count == 400)
            #expect(unpaged.mainEvents.count <= 10)
            #expect(unpaged.mainEvents.last == fixture.manifest.history.liveEnd.rawValue)
            #expect(Set(historical).subtracting(unpaged.mainEvents).count >= 390)
            #expect(!pages.isEmpty)
            #expect(after == before)
            #expect(before.state == serverState)
            let aliceMember = "room_member: \(fixture.alice.rawValue)|"
            #expect(before.derived.contains { $0.hasPrefix(aliceMember) })
            #expect(order.mainGaps.isEmpty)
            #expect(order.mainEvents == server)
            #expect(Set(historical).isSubset(of: order.mainEvents))
        }
    }

    /// C46 (DC 6.10, "`end` omitted at room start in /messages"), a server-quirk case per face: Alice syncs the permalink
    /// room's last ten events and pages back to its creation. Her pages stop at the room's start: main opens with the
    /// room-start boundary, holds no gap and the server's order, every event once; a later backfill demand toward the
    /// start finds nothing to fill and sends no `/messages` request. Under `specMinimum` the final page carries no `end`
    /// (the proxy drops it from an empty chunk, as a lazy server answers at the start), which must read as the start
    /// rather than as a page that failed or a gap left open.
    @Test(.tags(.serverQuirks), arguments: ServerFace.allCases)
    func backPaginationToTheRoomsCreationEndsAtItsStartWithNoGapAndAsksNothingMore(face: ServerFace) async throws {
        try await SeededHistoryFixture.with(face: face) { fixture in
            // Arrange
            let room = fixture.manifest.permalink.room
            try await fixture.syncer.sync(limit: 10)
            let unpaged = try await fixture.storedOrder(of: room)

            // Act
            let pages = try await fixture.paginateToRoomStart(room, rounds: 10)
            let order = try await fixture.storedOrder(of: room)
            let requests = try await fixture.fabricRequests(startingWith: "/messages")
            let again = await fixture.controller.paginate(.searchBackfill(room))
            let requestsAfter = try await fixture.fabricRequests(startingWith: "/messages")
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(unpaged.mainGaps.count == 1)
            #expect(!pages.isEmpty)
            #expect(pages.allSatisfy { if case .paged = $0 { true } else { false } })
            #expect(order.main.first == "boundary:\(TimelineBoundary.roomStart.rawValue)")
            #expect(order.mainBoundaries.count == 1)
            #expect(order.mainGaps.isEmpty)
            #expect(order.islands.isEmpty)
            #expect(order.mainEvents == server)
            #expect(Set(order.mainEvents).count == order.mainEvents.count)
            #expect(requests >= 1)
            #expect(again == .nothingToFill)
            #expect(requestsAfter == requests)
        }
    }

    /// DC 7.5: a permalink to an old message on a cold store becomes an island centred on it by tuwunel's `/context`;
    /// paging forward through the island's newer gap reaches main, folds the island into it, and main then holds the
    /// server's order from the island's first event to the live end, every event once.
    @Test func permalinkOnAColdStoreIsAnIslandCentredByTuwunelsContextThatFoldsIntoMain() async throws {
        try await SeededHistoryFixture.with { fixture in
            // Arrange
            let room = fixture.manifest.permalink.room
            try await fixture.syncer.sync(limit: 10)
            let focus = fixture.manifest.permalink.events[20]

            // Act
            let opened = await fixture.controller.paginate(.focus(room, focus))
            let island = try await fixture.storedOrder(of: room)
            var folded = island
            for _ in 0..<5 where !folded.islands.isEmpty {
                guard let newer = folded.islands.first?.last, let gap = GapIDs.parse(newer) else {
                    break
                }
                _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(500)))
                folded = try await fixture.storedOrder(of: room)
            }
            let server = try await fixture.serverOrder(of: room)

            // Assert
            guard case .focused(.placed(let placement)) = opened else {
                Issue.record("not placed: \(opened)")
                return
            }
            #expect(placement.role == .island)
            let islandEvents = island.islands.first?.filter { $0.hasPrefix("$") } ?? []
            let position = islandEvents.firstIndex(of: focus.rawValue) ?? -1
            #expect(position > 0)
            #expect(abs(position - (islandEvents.count - 1 - position)) <= 1)
            #expect(Self.isContiguous(islandEvents, in: server))
            #expect(folded.islands.isEmpty)
            let first = try #require(islandEvents.first)
            #expect(folded.mainEvents.drop { $0 != first } == server.drop { $0 != first })
            #expect(Set(folded.mainEvents).count == folded.mainEvents.count)
        }
    }

    /// DC 8.5 "Thread list": the threads room holds Bob's 51 threads under one later message, the only event Alice's
    /// sync of one places. The first page holds 50 roots and a `next_batch`, the second the last root and none, both
    /// asked with `include=all` and the second from the first's token. The roots come back in tuwunel's order, each
    /// stored unplaced (the room's own order places it when its pagination reaches it) and each with its thread's
    /// summary from the reply bundled in it, which is what the threads panel lists; nothing is fetched by ID.
    @Test func threadListPagesTuwunelsFiftyRootsThenTheLastStoringEachUnplacedWithItsSummary() async throws {
        try await SeededHistoryFixture.with { fixture in
            // Arrange
            let room = fixture.manifest.threads.room
            let threads = fixture.manifest.threads.threads
            let synced = try await fixture.syncer.sync(limit: 1)
            let placed = try await fixture.storedOrder(of: room).mainEvents
            let loader = fixture.threadLoader
            let mark = try await fixture.net.proxy.log().count

            // Act
            let first = try await loader.threadList(of: room, from: nil, trace: .random())
            var second: ThreadListPage?
            if let next = first.next {
                second = try await loader.threadList(of: room, from: next, trace: .random())
            }
            let requests = try await fixture.net.proxy.finishedLog(since: mark) { $0.path.hasSuffix("/threads") }
            let server = try await fixture.serverThreadRoots(of: room)
            let roots = first.roots + (second?.roots ?? [])
            let stored = try await fixture.storedRoots(roots, in: room)
            let summaries = try await fixture.threadSummaries(of: roots)
            let fetchesById = try await fixture.fabricRequests(startingWith: "/event/")

            // Assert
            #expect(synced.limited[room] == .limited)
            #expect(placed == [fixture.manifest.threads.after.rawValue])
            #expect(first.roots.count == 50)
            #expect(first.next != nil)
            #expect(second?.roots.count == 1)
            #expect(second.map { $0.next == nil } == true)
            #expect(roots == server)
            #expect(Set(roots) == Set(threads.map(\.root)))
            #expect(requests.map { $0.query["include"] } == ["all", "all"])
            #expect(requests.map { $0.query["from"] } == [nil, first.next?.rawValue])
            #expect(requests.allSatisfy { $0.status == 200 })
            #expect(stored == Array(repeating: .unplaced, count: 51))
            #expect(fetchesById == 0)
            let latest = Dictionary(uniqueKeysWithValues: threads.map { ($0.root, $0.reply) })
            #expect(summaries.map(\.root) == roots)
            #expect(summaries.allSatisfy { $0.latest == latest[$0.root] })
        }
    }

    /// Law 13 (DC 8.8), tuwunel's part: Alice's sync of ten holds Bob's ten replies and none of the messages they
    /// answer. Loading each reply target asks tuwunel's `/event` once and stores what it answers unplaced; three IDs
    /// tuwunel does not know are asked once, answered 404 and remembered as not found; a loader over the same store
    /// built afresh (a relaunch) answers all thirteen from the store without a request.
    @Test func eventByIdAsksTuwunelOnceForEachReplyTargetAndUnknownIdAndARelaunchAsksNothing() async throws {
        try await SeededHistoryFixture.with { fixture in
            // Arrange
            let room = fixture.manifest.replies.room
            let targets = fixture.manifest.replies.targets
            try await fixture.syncer.sync(limit: 10)
            let placed = try await fixture.storedOrder(of: room).mainEvents
            let unknown = try (0..<3).map { try EventId("$unknown\($0):fabric.test") }
            let loader = fixture.loader

            // Act
            var loads: [EventLoad] = []
            for id in targets + unknown {
                loads.append(await loader.load(id, in: room, trace: .random()))
            }
            let requests = try await fixture.eventRequests(for: targets + unknown)
            let relaunched = fixture.relaunchedLoader
            var again: [EventLoad] = []
            for id in targets + unknown {
                again.append(await relaunched.load(id, in: room, trace: .random()))
            }
            let requestsAfterTheRelaunch = try await fixture.eventRequests(for: targets + unknown)

            // Assert
            #expect(placed == fixture.manifest.replies.replies.map(\.rawValue))
            #expect(requests == Array(repeating: 1, count: 13))
            #expect(loads.prefix(10).allSatisfy { if case .stored(let loaded) = $0 { loaded.placement == .unplaced } else { false } })
            #expect(Array(loads.suffix(3)) == [.notFound, .notFound, .notFound])
            #expect(requestsAfterTheRelaunch == requests)
            #expect(again.prefix(10).allSatisfy { if case .stored(let loaded) = $0 { loaded.placement == .unplaced } else { false } })
            #expect(Array(again.suffix(3)) == [.notFound, .notFound, .notFound])
        }
    }

    /// Whether `events` appear in `server` as one contiguous run.
    private static func isContiguous(_ events: [String], in server: [String]) -> Bool {
        guard let first = events.first, let start = server.firstIndex(of: first), start + events.count <= server.count else {
            return false
        }
        return Array(server[start..<(start + events.count)]) == events
    }
}
