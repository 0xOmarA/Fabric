import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The history fetch for search against tuwunel (`docs/research/search-coverage.md` 2.2): Alice's store with DC's
/// projections, the real coordinator and pagination controller behind the scenario's proxy, every clock manual. Bob
/// writes the history; Alice syncs the five newest events of each room, as a first sign-in does, then the fetch pages.
@Suite(.serialized, .scratchDirectory)
struct HistoryFetchIntegrationTests {
    /// A first sign-in's rooms are "not downloaded"; the fetch pages every joined room to its start, placing the server's
    /// order with no hole, then says "all of it", finishes, and a second drain asks the server nothing. Fails if the fetch
    /// stopped short, skipped a room, left a hole, or asked a complete room again; or if the reading never said "not
    /// downloaded".
    @Test func fetchPagesEveryJoinedRoomToItsStartThenAsksNoMore() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let big = try await fixture.sharedRoom(name: "Big")
            let small = try await fixture.sharedRoom(name: "Small")
            try await fixture.bobSends(300, prefix: "big", in: big)
            try await fixture.bobSends(40, prefix: "small", in: small)
            try await fixture.syncer.sync(limit: 5)
            let before = try await Self.searched([big, small], fixture)
            let fetch = HistoryFetch(parts: Self.parts(fixture))

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let after = try await Self.searched([big, small], fixture)
            let requests = try await fixture.fabricRequests(startingWith: "/messages")
            let again = try await Self.drainToEnd(fetch, fixture)
            let requestsAgain = try await fixture.fabricRequests(startingWith: "/messages")
            let bigOrder = try await fixture.storedOrder(of: big)
            let smallOrder = try await fixture.storedOrder(of: small)

            // Assert
            #expect(before.values.allSatisfy { if case .notDownloaded = $0 { true } else { false } })
            #expect(stop == .finished)
            #expect(after == [big: .all(.roomStart), small: .all(.roomStart)])
            #expect(bigOrder.mainGaps.isEmpty && smallOrder.mainGaps.isEmpty)
            #expect(bigOrder.mainEvents == (try await fixture.serverOrder(of: big)))
            #expect(smallOrder.mainEvents == (try await fixture.serverOrder(of: small)))
            #expect(requests >= 3)
            #expect(again == .finished)
            #expect(requestsAgain == requests)
        }
    }

    /// Stopped after two pages and started again by a new fetch (as after a quit or a crash, with nothing kept but the
    /// store), it asks each of two rooms with the same history for the same number of pages, however the stop fell
    /// between them, and both end with the server's order and no hole. Fails if a committed page were asked again or a
    /// stop left a hole.
    @Test func resumesWhereItStoppedWithNoPageTwiceAndNoHole() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let stopped = try await fixture.sharedRoom(name: "Stopped")
            let straight = try await fixture.sharedRoom(name: "Straight")
            try await fixture.bobSends(700, prefix: "s", in: stopped)
            try await fixture.bobSends(700, prefix: "t", in: straight)
            try await fixture.syncer.sync(limit: 5)
            let pages = Shared(0)
            let first = HistoryFetch(
                parts: Self.parts(fixture) { demand in
                    let page = pages.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    guard page <= 2 else {
                        return nil
                    }
                    return await fixture.controller.paginate(demand)
                })

            // Act
            let interrupted = try await Self.drainToEnd(first, fixture)
            let resumed = try await Self.drainToEnd(HistoryFetch(parts: Self.parts(fixture)), fixture)
            let stoppedRequests = try await Self.messagesRequests(of: stopped, fixture)
            let straightRequests = try await Self.messagesRequests(of: straight, fixture)

            // Assert
            #expect(interrupted == .cancelled)
            #expect(resumed == .finished)
            #expect(stoppedRequests == straightRequests)
            #expect(stoppedRequests >= 3)
            #expect((try await fixture.storedOrder(of: stopped)).mainEvents == (try await fixture.serverOrder(of: stopped)))
            #expect((try await fixture.storedOrder(of: straight)).mainEvents == (try await fixture.serverOrder(of: straight)))
        }
    }

    /// While the app's own request waits (a visible read held at the proxy), the fetch does not even ask for a page; when
    /// it is answered, the fetch pages. The coordinator counts the held request as the account's foreground work. The
    /// fetch's asks are counted where it makes them, before any network wait, so a page on its way to the proxy cannot
    /// hide one. The test waits for the proxy to hold the request, then with `quiescent()`: `idle()` would wait for the
    /// held answer too. Fails if the fetch did not wait for the coordinator, or the coordinator did not count a visible request.
    @Test func theAppsOwnRequestsGoFirst() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Waiting")
            try await fixture.bobSends(30, prefix: "w", in: room)
            try await fixture.syncer.sync(limit: 5)
            try await fixture.net.proxy.addRule(ProxyMatch(method: .get, path: "^/_matrix/client/v3/joined_rooms$"), .hold(name: "joined", until: .release))
            let held = fixture.time.activity.root("test.visible") {
                try? await fixture.net.coordinator.send(GetJoinedRooms(), scope: fixture.net.scope, options: fixture.net.options(.visible))
            }
            _ = try await fixture.net.proxy.awaitPending(.holdsNamed("joined"), .atLeast(1))
            await fixture.time.activity.quiescent()
            let counted = fixture.net.coordinator.foregroundCount(of: fixture.net.scope)
            let asks = Shared(0)
            let controller = fixture.controller
            let fetch = HistoryFetch(
                parts: Self.parts(fixture) { demand in
                    asks.withLock { $0 += 1 }
                    return await controller.paginate(demand)
                })
            let done = Shared<HistoryFetchStop?>(nil)

            // Act
            let run = fixture.time.activity.root("test.fetch") {
                let stop = await fetch.drain()
                done.withLock { $0 = stop }
            }
            await fixture.time.activity.quiescent()
            let asksWhileHeld = asks.withLock { $0 }
            _ = try await fixture.net.proxy.release(name: "joined")
            _ = await held.value
            let stop = try await Self.finish(run, done, fixture)
            let pagesAfter = try await fixture.fabricRequests(startingWith: "/messages")

            // Assert
            #expect(counted == 1)
            #expect(asksWhileHeld == 0)
            #expect(stop == .finished)
            #expect(pagesAfter >= 1)
        }
    }

    /// A 429 on a page holds the next page for the server's whole stated wait: nothing more reaches `/messages` after 29
    /// of its 30 seconds, and the loop completes the room after the rest. Fails if a page were sent before the wait
    /// ended, or the loop never came back to the room.
    @Test func aRateLimitIsObeyedForItsWholeWait() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Limited")
            try await fixture.bobSends(300, prefix: "l", in: room)
            try await fixture.syncer.sync(limit: 5)
            try await fixture.net.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/messages$"),
                .replace(ReplacementResponse(status: 429, body: .json(["errcode": "M_LIMIT_EXCEEDED"]), headers: ["Retry-After": "30"]), forward: .never),
                times: 1)
            let wakeups = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
            let loop = HistoryFetchLoop(fetch: HistoryFetch(parts: Self.parts(fixture)), wakeups: wakeups, time: fixture.time)

            // Act
            let run = fixture.time.activity.root("historyFetch.test") {
                try? await loop.run(liveness: LivenessReporter(loop: HistoryFetchLoop.name))
            }
            _ = await fixture.time.activity.idle()
            let afterRefusal = try await fixture.fabricRequests(startingWith: "/messages")
            await fixture.net.advance(by: .seconds(29), step: .seconds(1))
            _ = await fixture.time.activity.idle()
            let after29 = try await fixture.fabricRequests(startingWith: "/messages")
            for _ in 0..<400 where try await Self.searched([room], fixture)[room] != .all(.roomStart) {
                await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
                _ = await fixture.time.activity.idle()
            }
            let reach = try await Self.searched([room], fixture)
            run.cancel()
            await run.value

            // Assert
            #expect(afterRefusal == 1)
            #expect(after29 == 1)
            #expect(reach[room] == .all(.roomStart))
        }
    }

    /// A room whose newest gap eviction left is not fetched again: the store's budget removed those events after they
    /// were stored, and fetching them would only feed the next eviction. Fails if the fetch paged an eviction gap.
    @Test func anEvictionGapIsNotFetchedAgain() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Evicted")
            try await fixture.bobSends(60, prefix: "e", in: room)
            try await fixture.syncer.sync(limit: 5)
            try await fixture.write { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(room) else {
                    return
                }
                try txn.execute(EvictionGapWrite.mark, nid, effect: .bookkeeping)
            }
            let fetch = HistoryFetch(parts: Self.parts(fixture))

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let requests = try await fixture.fabricRequests(startingWith: "/messages")

            // Assert
            #expect(stop == .finished)
            #expect(requests == 0)
        }
    }

    /// Fetching history sends nothing another person can see: no read receipt, no read marker, no typing notice, no
    /// presence. Fails if a page's placement sent any of them.
    @Test func fetchingHistoryMarksNothingRead() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Quiet")
            try await fixture.bobSends(300, prefix: "q", in: room)
            try await fixture.syncer.sync(limit: 5)
            let fetch = HistoryFetch(parts: Self.parts(fixture))

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let visible = try await fixture.net.proxy.counters().operations.filter { entry in
                ["/receipt", "/read_markers", "/typing", "/presence", "/sendToDevice"].contains { entry.key.contains($0) }
            }

            // Assert
            #expect(stop == .finished)
            #expect(visible.isEmpty)
        }
    }

    /// The first page goes to the room the person opened most recently, and newest history first within it. Fails if the
    /// fetch ignored the person's use or paged a room from its start.
    @Test func theRoomOpenedMostRecentlyGoesFirst() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let older = try await fixture.sharedRoom(name: "Opened long ago")
            let recent = try await fixture.sharedRoom(name: "Opened just now")
            try await fixture.bobSends(300, prefix: "o", in: older)
            try await fixture.bobSends(300, prefix: "r", in: recent)
            try await fixture.syncer.sync(limit: 5)
            try await Self.opened(older, at: 1_000, fixture)
            try await Self.opened(recent, at: 2_000, fixture)
            let firstRoom = Shared<RoomId?>(nil)
            let fetch = HistoryFetch(
                parts: Self.parts(fixture) { demand in
                    guard case .historyFetch(let room) = demand else {
                        return nil
                    }
                    firstRoom.withLock { $0 = $0 ?? room }
                    return nil
                })

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)

            // Assert
            #expect(stop == .cancelled)
            #expect(firstRoom.withLock { $0 } == recent)
        }
    }

    /// Once no room has a gap, the loop holds no timer and sends nothing, and a later commit wakes it for one plan that
    /// asks nothing. Fails if the finished fetch kept a timer (a poll) or asked again.
    @Test func aFinishedFetchHoldsNoTimerAndAsksNothing() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Finished")
            try await fixture.bobSends(60, prefix: "f", in: room)
            try await fixture.syncer.sync(limit: 5)
            let wakeups = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
            let loop = HistoryFetchLoop(fetch: HistoryFetch(parts: Self.parts(fixture)), wakeups: wakeups, time: fixture.time)
            let run = fixture.time.activity.root("historyFetch.test") {
                try? await loop.run(liveness: LivenessReporter(loop: HistoryFetchLoop.name))
            }
            for _ in 0..<200 where try await Self.searched([room], fixture)[room] != .all(.roomStart) {
                await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
                _ = await fixture.time.activity.idle()
            }
            let requests = try await fixture.fabricRequests(startingWith: "/messages")

            // Act
            _ = await fixture.time.activity.idle()
            let timers = fixture.net.clocks.sleepers.filter { $0.label?.hasPrefix("historyFetch") == true }
            wakeups.publish(())
            _ = await fixture.time.activity.idle()
            let timersAfterWake = fixture.net.clocks.sleepers.filter { $0.label?.hasPrefix("historyFetch") == true }
            let requestsAfterWake = try await fixture.fabricRequests(startingWith: "/messages")
            run.cancel()
            await run.value

            // Assert
            #expect(try await Self.searched([room], fixture)[room] == .all(.roomStart))
            #expect(timers.isEmpty)
            #expect(timersAfterWake.isEmpty)
            #expect(requestsAfterWake == requests)
        }
    }

    /// A room whose pages keep failing is retried at a growing pace, holding exactly one timer while it backs off, and
    /// after six failures in a row the loop holds none. Fails if failures were retried at once (a flood), forever, or
    /// without a timer the clock can see.
    @Test func aFailingRoomBacksOffAndStopsAfterSixFailures() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Failing")
            try await fixture.bobSends(30, prefix: "x", in: room)
            try await fixture.syncer.sync(limit: 5)
            let attempts = Shared(0)
            let wakeups = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
            let fetch = HistoryFetch(
                parts: Self.parts(fixture) { _ in
                    attempts.withLock { $0 += 1 }
                    return .storeFailed(.busy)
                })
            let loop = HistoryFetchLoop(fetch: fetch, wakeups: wakeups, time: fixture.time)
            let run = fixture.time.activity.root("historyFetch.test") {
                try? await loop.run(liveness: LivenessReporter(loop: HistoryFetchLoop.name))
            }
            _ = await fixture.time.activity.idle()

            // Act
            let first = attempts.withLock { $0 }
            let firstTimers = fixture.net.clocks.sleepers.filter { $0.label == "historyFetch.retry" }.count
            await fixture.net.advance(by: .seconds(29), step: .seconds(1))
            _ = await fixture.time.activity.idle()
            let before30 = attempts.withLock { $0 }
            await fixture.net.advance(by: .seconds(2 * 3_600), step: .seconds(10))
            _ = await fixture.time.activity.idle()
            let total = attempts.withLock { $0 }
            let timersAtEnd = fixture.net.clocks.sleepers.filter { $0.label?.hasPrefix("historyFetch") == true }.count
            run.cancel()
            await run.value

            // Assert
            #expect(first == 1)
            #expect(firstTimers == 1)
            #expect(before30 == 1)
            #expect(total == HistoryFetch.failureLimit)
            #expect(timersAtEnd == 0)
        }
    }

    // MARK: - Support

    /// The fetch's parts over the fixture: its readers, the controller (or `paging`), the coordinator's quiet signal, a
    /// Mac on mains, the manual clocks, a server time three days after the epoch.
    static func parts(_ fixture: HistoryFixture, paging: (@Sendable (PaginationDemand) async -> PaginationResult?)? = nil) -> HistoryFetchParts {
        let controller = fixture.controller
        let coordinator = fixture.net.coordinator
        let scope = fixture.net.scope
        return HistoryFetchParts(
            readers: fixture.readers, paging: paging ?? { await controller.paginate($0) },
            quiet: { await coordinator.untilForegroundQuiet(scope) },
            power: MainsPower(), time: fixture.time, serverNow: { ServerInstant(milliseconds: 3 * 86_400_000) })
    }

    /// Runs `fetch.drain()` as a tracked root, moving the clocks a page's pace at a time until it returns.
    static func drainToEnd(_ fetch: HistoryFetch, _ fixture: HistoryFixture) async throws -> HistoryFetchStop {
        let done = Shared<HistoryFetchStop?>(nil)
        let run = fixture.time.activity.root("test.fetch") {
            let stop = await fetch.drain()
            done.withLock { $0 = stop }
        }
        return try await finish(run, done, fixture)
    }

    /// Moves the clocks 250 ms at a time, at most 2,000 times, until `run` set `done`.
    static func finish(_ run: Task<Void, Never>, _ done: Shared<HistoryFetchStop?>, _ fixture: HistoryFixture) async throws -> HistoryFetchStop {
        for _ in 0..<2_000 {
            _ = await fixture.time.activity.idle()
            if let stop = done.withLock({ $0 }) {
                await run.value
                return stop
            }
            await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
        }
        run.cancel()
        throw HistoryFetchTestFailure.neverFinished
    }

    /// How far back search covers each of `rooms`.
    static func searched(_ rooms: [RoomId], _ fixture: HistoryFixture) async throws -> [RoomId: SearchedHistory] {
        try await fixture.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of(rooms, in: snapshot) }
    }

    /// The `/messages` requests of `room` the proxy forwarded.
    static func messagesRequests(of room: RoomId, _ fixture: HistoryFixture) async throws -> Int {
        try await fixture.net.proxy.counters().requests.filter { entry in
            let key = entry.key.removingPercentEncoding ?? entry.key
            return key.contains(room.rawValue) && key.hasSuffix("/messages")
        }.values.reduce(0, +)
    }

    /// Records that the person opened `room` at `milliseconds` (homeserver time).
    static func opened(_ room: RoomId, at milliseconds: Int64, _ fixture: HistoryFixture) async throws {
        try await fixture.write { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                return
            }
            try txn.execute(RoomOpenedWrite.upsert, Parameters(nid, milliseconds), effect: .bookkeeping)
        }
    }
}

/// A value the test and the fetch's closures share.
final class Shared<Value: Sendable>: Sendable {
    /// The value.
    private let value: Mutex<Value>

    /// A box holding `value`.
    init(_ value: Value) {
        self.value = Mutex(value)
    }

    /// Runs `body` on the value under the lock.
    func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
        value.withLock { body(&$0) }
    }
}

/// A Mac on its power adapter.
struct MainsPower: HistoryFetchPower {
    func reading() -> PowerReading {
        PowerReading(source: .mains, lowPowerMode: false)
    }
}

/// Why a test of the fetch failed to run.
private enum HistoryFetchTestFailure: Error {
    /// The drain never returned within its bound.
    case neverFinished
}

/// Marks every gap of a room's main sequence as left by eviction (`timeline_gap.cause` 6).
private enum EvictionGapWrite: StoreStatement {
    /// The update.
    case mark

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        "UPDATE timeline_gap SET cause = 6 WHERE sequence_id IN (SELECT sequence_id FROM timeline_sequence WHERE room_nid = ? AND role = 1)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes `room_opened`.
private enum RoomOpenedWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// room, homeserver milliseconds.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO room_opened (room_nid, opened_ms) VALUES (?1, ?2)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
