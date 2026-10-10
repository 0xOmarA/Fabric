import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Pagination, focused views and fetch by ID against tuwunel through the fault proxy, with Bob's history
/// written by nio (DC 7.4, 7.5, 8.8). The third-party oracle is tuwunel's own `/messages` order, paged to the
/// room's start as Alice.
@Suite(.serialized, .scratchDirectory)
struct PaginationIntegrationTests {
    /// DC 7.5: a permalink to an old message on a cold cache becomes an island centred on it; paging forward
    /// through the island's newer gap reaches main, folds the island into it, and main then holds the server's
    /// order from the island's first event to the live end, every event once.
    @Test func permalinkColdCacheCentresAndMergesToLiveEnd() async throws {
        try await HistoryFixture.with(suite: "w52-permalink") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "permalink")
            let sent = try await fixture.bobSends(80, prefix: "permalink", in: room)
            try await fixture.syncer.sync(limit: 10)
            let focus = sent[20]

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

    /// R1-B1: another demand (a visible-gap scroll) fills and closes the gap first; the notification gap fill
    /// then finds no work and succeeds without a request of its own, and every event is placed once.
    @Test func gapFillClosedByAnotherDemandSucceedsWithoutRequest() async throws {
        try await HistoryFixture.with(suite: "w52-r1b1") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "r1b1")
            try await fixture.bobSends(3, prefix: "before", in: room)
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(30, prefix: "gap", in: room)
            try await fixture.syncer.sync(limit: 10)
            let lastGap = try await fixture.storedOrder(of: room).mainGaps.last
            let gap = try #require(lastGap.flatMap(GapIDs.parse))
            let intent = try await fixture.createGapFill(gap, in: room)
            _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(500)))
            let requestsBefore = try await fixture.fabricRequests(startingWith: "/messages")

            // Act
            let outcome = await fixture.run(intent)
            let requestsAfter = try await fixture.fabricRequests(startingWith: "/messages")
            let order = try await fixture.storedOrder(of: room)
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(requestsBefore >= 1)
            #expect(requestsAfter == requestsBefore)
            #expect(order.mainGaps.count == 1)
            #expect(Array(order.mainEvents.suffix(33)) == Array(server.suffix(33)))
            #expect(Set(order.mainEvents).count == order.mainEvents.count)
        }
    }

    /// DC 7.4 "Progress required", "Errors never mean start of room": the proxy answers two pages with an empty
    /// chunk whose `end` is the request's `from`, then a 403 (each fault rule is added only once the previous
    /// one is spent, because every matching proxy rule applies to a request); the empty pages count against the
    /// gap, the refusal makes it `unavailable`, and no boundary is ever placed; after the user's retry tuwunel's
    /// real pages close the gap onto the older events.
    @Test func emptyPagesForbiddenThenEventsNeverRoomStart() async throws {
        try await HistoryFixture.with(suite: "w52-empty") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "empty pages")
            try await fixture.bobSends(3, prefix: "before", in: room)
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(30, prefix: "gap", in: room)
            try await fixture.syncer.sync(limit: 10)
            let lastGap = try await fixture.storedOrder(of: room).mainGaps.last
            let gap = try #require(lastGap.flatMap(GapIDs.parse))
            let backward = try #require(try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(GapTokenQuery.backward, gap.value).first })
            let messages = ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/messages$")
            try await fixture.net.proxy.addRule(
                messages, .replace(ReplacementResponse(status: 200, body: .json(["start": .string(backward), "end": .string(backward), "chunk": []])), forward: .never),
                times: 2)
            let target = try VisibleItemTarget(100)

            // Act
            var stops: [PaginationResult] = []
            var boundaries: [Int] = []
            for _ in 0..<2 {
                stops.append(await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target)))
                boundaries.append(try await fixture.storedOrder(of: room).mainBoundaries.count)
                fixture.clock.advance(by: .seconds(3_600))
            }
            try await fixture.net.proxy.addRule(
                messages, .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "no"])), forward: .never), times: 1)
            stops.append(await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target)))
            boundaries.append(try await fixture.storedOrder(of: room).mainBoundaries.count)
            try await fixture.controller.resetUnavailable(gap)
            let retried = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
            let order = try await fixture.storedOrder(of: room)
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(stops.prefix(2).allSatisfy { if case .paged(let report) = $0 { report.stop == .noProgress } else { false } })
            #expect(stops.last == .unavailable(gap))
            #expect(boundaries == [0, 0, 0])
            guard case .paged(let report) = retried else {
                Issue.record("not paged: \(retried)")
                return
            }
            #expect(report.stop == .gapClosed)
            #expect(order.mainBoundaries.isEmpty)
            #expect(Array(order.mainEvents.suffix(33)) == Array(server.suffix(33)))
        }
    }

    /// Law 19: a `/messages` answer the proxy holds while the notification gap fill closes the same gap is
    /// discarded by its commit's check (nothing placed twice, nothing out of order); an answer held while
    /// nothing changes is applied to its gap.
    @Test func delayedMessagesResponseAppliedToItsGapOrDiscarded() async throws {
        try await HistoryFixture.with(suite: "w52-law19") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "law 19")
            try await fixture.bobSends(3, prefix: "before", in: room)
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(40, prefix: "first gap", in: room)
            try await fixture.syncer.sync(limit: 10)
            let lastGap = try await fixture.storedOrder(of: room).mainGaps.last
            let gap = try #require(lastGap.flatMap(GapIDs.parse))
            let messages = ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/messages$")
            try await fixture.net.proxy.addRule(messages, .hold(name: "page", until: .release), times: 1)
            let controller = fixture.controller
            let target = try VisibleItemTarget(10)

            // Act
            async let delayed = controller.paginate(.visibleGap(gap, targetVisibleItems: target))
            try await eventually("the page is held") { try await fixture.net.proxy.pending().holds.contains("page") }
            let fill = await fixture.run(try await fixture.createGapFill(gap, in: room))
            _ = try await fixture.net.proxy.release(name: "page")
            let discarded = await delayed
            let afterDiscard = try await fixture.storedOrder(of: room)
            try await fixture.bobSends(40, prefix: "second gap", in: room)
            try await fixture.syncer.sync(limit: 10)
            let lastSecondGap = try await fixture.storedOrder(of: room).mainGaps.last
            let secondGap = try #require(lastSecondGap.flatMap(GapIDs.parse))
            let wide = try VisibleItemTarget(100)
            try await fixture.net.proxy.addRule(messages, .hold(name: "second", until: .release), times: 1)
            async let held = controller.paginate(.visibleGap(secondGap, targetVisibleItems: wide))
            try await eventually("the second page is held") { try await fixture.net.proxy.pending().holds.contains("second") }
            _ = try await fixture.net.proxy.release(name: "second")
            let applied = await held
            let afterApply = try await fixture.storedOrder(of: room)
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(fill == .succeeded || fill == .removed)
            guard case .paged(let stale) = discarded, case .paged(let fresh) = applied else {
                Issue.record("unexpected results \(discarded) \(applied)")
                return
            }
            #expect(stale.stop == .discardedStale)
            #expect(stale.placed == 0)
            #expect(Array(afterDiscard.mainEvents.suffix(43)) == Array(server.prefix(server.count - 40).suffix(43)))
            #expect(fresh.placed == 30)
            #expect(fresh.stop == .gapClosed)
            #expect(Array(afterApply.mainEvents.suffix(83)) == Array(server.suffix(83)))
            #expect(Set(afterApply.mainEvents).count == afterApply.mainEvents.count)
        }
    }

    /// Law 13 (DC 8.8): a cold start whose timeline holds ten replies to messages it never received loads each
    /// reply target from five places at once and asks tuwunel for each exactly once; unknown IDs are asked once
    /// and remembered as not found; a new loader over the same store (a relaunch) asks for nothing.
    @Test func coldStartFetchesEachMissingIdOnce() async throws {
        try await HistoryFixture.with(suite: "w52-coldstart") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "cold start")
            let targets = try await fixture.bobSends(10, prefix: "target", in: room)
            for target in targets {
                _ = try await fixture.bob.peer.send(
                    "send_event",
                    [
                        "room": .string(room.rawValue), "type": "m.room.message",
                        "content": ["msgtype": "m.text", "body": "reply", "m.relates_to": ["m.in_reply_to": ["event_id": .string(target.rawValue)]]],
                    ])
            }
            try await fixture.syncer.sync(limit: 10)
            let unknown = try (0..<3).map { try EventId("$unknown\($0):example.org") }
            let loader = fixture.loader

            // Act
            let loads = await withTaskGroup(of: EventLoad.self) { group in
                for id in targets + unknown {
                    for _ in 0..<5 {
                        group.addTask { await loader.load(id, in: room, trace: .random()) }
                    }
                }
                return await group.reduce(into: [EventLoad]()) { $0.append($1) }
            }
            let counters = try await fixture.net.proxy.counters().requests
            let relaunched = EventLoader(
                sender: fixture.net.coordinator, account: fixture.net.account, readers: fixture.readers, writer: fixture.writer,
                settlement: FetchedEventSettlement(account: fixture.alice, payloads: NoStoredPayloads()), time: fixture.time)
            var again: [EventLoad] = []
            for id in targets + unknown {
                again.append(await relaunched.load(id, in: room, trace: .random()))
            }
            let countersAfter = try await fixture.net.proxy.counters().requests

            // Assert
            let perTarget = (targets + unknown).map { id in
                counters.filter { ($0.key.removingPercentEncoding ?? $0.key).hasSuffix("/event/\(id.rawValue)") }.values.reduce(0, +)
            }
            #expect(perTarget == Array(repeating: 1, count: 13))
            #expect(loads.filter { if case .stored = $0 { true } else { false } }.count == 50)
            #expect(loads.filter { $0 == .notFound }.count == 15)
            #expect(countersAfter == counters)
            #expect(again.prefix(10).allSatisfy { if case .stored(let loaded) = $0 { loaded.placement == .unplaced } else { false } })
            #expect(again.suffix(3) == [.notFound, .notFound, .notFound])
        }
    }

    /// C23 (DC 7.4: pagination never writes current state): a room's 500-event history holds 400 state events
    /// (names, topics, power levels, Carol's joins and leaves) that later state supersedes. Alice syncs to the live
    /// end with a timeline of 10 (so at least 390 of them are reachable only through history), then pages the whole
    /// history back through the pagination controller. Her live
    /// state (the state map and every row derived from it) is the same before and after, and equals tuwunel's
    /// `/state`; every historical state event is placed in main, which then holds the server's order.
    @Test func backPaginating500LeavesLiveStateHashUnchanged() async throws {
        try await HistoryFixture.with(suite: "w52-c23-history") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "history")
            let historical = try await fixture.writeStateHistory(rounds: 100, in: room).map(\.rawValue)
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

    /// Whether `events` appear in `server` as one contiguous run.
    private static func isContiguous(_ events: [String], in server: [String]) -> Bool {
        guard let first = events.first, let start = server.firstIndex(of: first), start + events.count <= server.count else {
            return false
        }
        return Array(server[start..<(start + events.count)]) == events
    }
}

/// Gap IDs from stored-order items.
enum GapIDs {
    /// The gap of a `gap:<id>:<cause>` item.
    static func parse(_ item: String) -> GapID? {
        let parts = item.split(separator: ":")
        guard parts.count == 3, parts[0] == "gap", let raw = Int64(parts[1]) else {
            return nil
        }
        return try? GapID(raw)
    }
}

/// Reads a gap's backward token.
enum GapTokenQuery: StoreQuery {
    /// `backward_token`.
    case backward

    /// The gap.
    typealias Bindings = Int64
    /// The token.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT backward_token FROM timeline_gap WHERE gap_id = ?1 AND backward_token IS NOT NULL" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
