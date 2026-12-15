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
    /// An upgraded store has a closed room timeline and no thread order. If the old room page omitted a reply,
    /// history recovers it through relations and search finds it without opening the thread. If the room page held
    /// everything, the same upgrade repairs the order locally. Essential room pages precede both repairs.
    /// The omitted-reply fixture keeps the reply on the server and leaves the root's bundle unchanged.
    @Test(arguments: [(false, false), (true, false), (true, true)])
    func upgradeRepairsThreadHistoryAndSearchAfterMainHistory(scenario: (omittedReply: Bool, mainBackingOff: Bool)) async throws {
        // Arrange
        let (omittedReply, mainBackingOff) = scenario
        try await HistoryFixture.with(projecting: { user in
            HistoryFixture.projections(for: user) + [
                SearchIndex(ownUser: user, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(LocalSearchStore.receiveLimit))
            ]
        }) { fixture in
            let room = try await fixture.sharedRoom(name: "Existing thread")
            let essential = try await fixture.sharedRoom(name: "Room history first")
            let root = try await fixture.bobSends("Thread root", in: room)
            let reply = try await fixture.bob.sendThreadReply("threadcoverageoldreply", root: root, to: room)
            let latest = try await fixture.bob.sendThreadReply("Visible latest reply", root: root, to: room)
            try await fixture.bobSends(10, prefix: "after the thread", in: room)
            try await fixture.bobSends(12, prefix: "essential", in: essential)
            let sync = try await fixture.syncer.sync(limit: 3)
            let token = try SyncToken(sync.nextBatch)
            try await fixture.write { txn throws(StoreFailure) in
                try StreamPositionStore.advance(.skeleton(epoch: .first), to: token, filterDigest: [], receipt: .unstamped, in: &txn)
            }
            if omittedReply {
                let response = try await fixture.net.server.request(RawAdminRequest(
                    method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "80"]),
                    as: fixture.net.alice).requiring(status: 200..<300, path: "messages")
                let events = try response.document().root.member("chunk").elements()
                let page = try events.filter { try $0.decode(String.self, at: "event_id") != reply.rawValue }.map { try $0.value() }
                try await fixture.net.proxy.addRule(ProxyMatch(method: .get, path: "/messages$"),
                    .replace(ReplacementResponse(status: 200, body: .json(["chunk": .array(page), "start": "history"])), forward: .never), times: 1)
            }
            _ = await fixture.controller.paginate(.historyFetch(room))
            #expect(try await Self.searched([room], fixture)[room] == .all(.roomStart))
            let orderBefore = try await fixture.read { snapshot throws(StoreFailure) in
                try snapshot.query(HistoryThreadReplies.ofRoot, root.rawValue)
            }
            #expect(orderBefore.isEmpty)
            let before = try await Self.threadSearch(in: room, fixture)
            #expect(before.hits.map(\.event).contains(reply) == !omittedReply)
            #expect(before.coverage[room]?.isComplete == !omittedReply)

            try await fixture.net.proxy.resetCounters()
            let demands = Shared<[PaginationDemand]>([])
            let fetch = HistoryFetch(parts: Self.parts(fixture) { demand in
                demands.withLock { $0.append(demand) }
                if mainBackingOff, demand == .historyFetch(essential) { return .storeFailed(.busy) }
                return await fixture.controller.paginate(demand)
            })

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)

            // Assert
            if mainBackingOff {
                guard case .retry = stop else { Issue.record("the failed main page must still be retried"); return }
            } else {
                #expect(stop == .finished)
            }
            #expect(demands.withLock { $0.first } == .historyFetch(essential))
            let completed = try await fixture.read { snapshot throws(StoreFailure) in
                try snapshot.query(HistoryThreadReplies.ofRoot, root.rawValue)
            }
            #expect(completed == [reply, latest].map(\.rawValue))
            let after = try await Self.threadSearch(in: room, fixture)
            #expect(after.hits.map(\.event).contains(reply))
            #expect(after.coverage[room]?.isComplete == true)
            let requests = try await fixture.fabricRequests(startingWith: "/relations/")
            if omittedReply {
                #expect(requests > 0)
            } else {
                #expect(requests == 0)
            }

            #expect(try await Self.drainToEnd(HistoryFetch(parts: Self.parts(fixture)), fixture) == .finished)
            #expect(try await fixture.fabricRequests(startingWith: "/relations/") == requests)
        }
    }

    private static func threadSearch(in room: RoomId, _ fixture: HistoryFixture) async throws -> SearchPage {
        let session = SearchSession(readers: fixture.readers, damage: IgnoredDamage())
        let query = SearchQuery(text: UserText("threadcoverageoldreply"), scope: .rooms(SearchRooms(single: room)), sequence: 1)
        guard case .page(let page) = try await session.firstPage(query) else { throw SearchIntegrationError.superseded }
        return page
    }

    /// A newly joined room's first gap can already belong to a notification fill. Automatic
    /// history should serve the next room, then resume as soon as the fill releases the gap.
    @Test(arguments: [true, false])
    func automaticHistoryLeavesTheExactGapToItsNotificationFill(explicit: Bool) async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let busy = try await fixture.sharedRoom(name: "Checking notifications")
            let free = try await fixture.sharedRoom(name: "Other room")
            try await fixture.bobSends(15, prefix: "busy", in: busy)
            try await fixture.bobSends(15, prefix: "free", in: free)
            try await fixture.syncer.sync(limit: 3)
            let gap = try #require(try await fixture.storedOrder(of: busy).mainGaps.last.flatMap(GapIDs.parse))
            let active = Shared(true)
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            let controller = fixture.controller
            let fetch = HistoryFetch(parts: HistoryFetchParts(
                readers: fixture.readers, paging: { await controller.paginate($0) }, power: MainsPower(), disk: FixedDisk(free: nil),
                time: fixture.time, board: board, notificationPages: { _ in active.withLock { $0 } ? [gap] : [] }))

            // Act
            let first = try await Self.drainToEnd(fetch, fixture)
            let busyRequests = try await Self.messagesRequests(of: busy, fixture)
            let freeRequests = try await Self.messagesRequests(of: free, fixture)
            if explicit { board.ask(busy) } else { active.withLock { $0 = false } }
            let second = try await Self.drainToEnd(fetch, fixture)
            let coverage = try await Self.searched([busy, free], fixture)

            // Assert
            #expect(first == .waitingForNotifications)
            #expect(busyRequests == 0)
            #expect(freeRequests > 0)
            #expect(second == .finished)
            #expect(coverage[busy] == .all(.roomStart))
            #expect(coverage[free] == .all(.roomStart))
        }
    }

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

    /// The sync does not stand behind the app's other requests (owner 2026-11-22: "only behind what the person is
    /// looking at", which the pagination slots' priority order serves): while a visible read of the account is held at
    /// the proxy, the sync still asks for its pages. Fails if the sync waited for every foreground request, as it did
    /// before (it asked nothing while the read was held).
    @Test func theSyncDoesNotWaitForTheAppsOtherRequests() async throws {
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

            // Assert
            #expect(counted == 1)
            #expect(asksWhileHeld >= 1)
            #expect(stop == .finished)
        }
    }

    /// Below the free-disk floor the sync pauses before asking anything, and the board says why. Fails if it fetched
    /// onto a nearly full disk or the page could not tell the person.
    @Test func belowTheDiskFloorTheSyncPauses() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Full")
            try await fixture.bobSends(30, prefix: "d", in: room)
            try await fixture.syncer.sync(limit: 5)
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            let fetch = HistoryFetch(parts: Self.parts(fixture, board: board, disk: FixedDisk(free: HistoryFetch.diskFloor - 1)))

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let requests = try await fixture.fabricRequests(startingWith: "/messages")
            let progress = try await board.progress()

            // Assert
            #expect(stop == .paused(.diskAlmostFull))
            #expect(requests == 0)
            #expect(progress.state == .paused(.diskAlmostFull))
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

    /// Three pages are in flight at once, each of another conversation, and never a fourth: with every page held at a
    /// gate before it goes out, three pages of three rooms wait there and no fourth starts however long the pace runs;
    /// released, all four rooms reach their start with at most three pages ever in flight. Fails if the sync sent one page
    /// at a time (as it did before), more than three, or two of one conversation at once.
    @Test func threePagesOfThreeConversationsAreInFlightAtOnce() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for name in ["One", "Two", "Three", "Four"] {
                let room = try await fixture.sharedRoom(name: name)
                try await fixture.bobSends(300, prefix: name, in: room)
                rooms.append(room)
            }
            try await fixture.syncer.sync(limit: 5)
            let gate = TrackedStream<Void>.makeStream()
            let flights = Shared(PageFlights())
            let controller = fixture.controller
            let done = Shared<HistoryFetchStop?>(nil)
            let fetch = HistoryFetch(
                parts: Self.parts(fixture) { demand in
                    guard case .historyFetch(let room) = demand else {
                        return nil
                    }
                    flights.withLock { $0.start(room) }
                    var waiting = gate.stream.makeAsyncIterator()
                    _ = await waiting.next()
                    flights.withLock { $0.end(room) }
                    return await controller.paginate(demand)
                })

            // Act
            let run = fixture.time.activity.root("test.fetch") {
                let stop = await fetch.drain()
                done.withLock { $0 = stop }
            }
            for _ in 0..<20 {
                await fixture.time.activity.quiescent()
                await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
            }
            await fixture.time.activity.quiescent()
            let whileHeld = flights.withLock { $0 }
            gate.continuation.finish()
            let stop = try await Self.finish(run, done, fixture)
            let reach = try await Self.searched(rooms, fixture)
            let atEnd = flights.withLock { $0 }

            // Assert
            #expect(whileHeld.now.count == 3)
            #expect(whileHeld.started == 3)
            #expect(atEnd.most == 3)
            #expect(!atEnd.twoOfOneRoom)
            #expect(stop == .finished)
            #expect(rooms.allSatisfy { reach[$0] == .all(.roomStart) })
        }
    }

    /// The progress board follows the sync: after sign-in every conversation is "not started" and the sync "running";
    /// at the end every conversation is done with its beginning reached and the sync "complete". Fails if the page could
    /// not tell started from not started, or never reported the end.
    @Test func theProgressBoardFollowsTheSync() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let big = try await fixture.sharedRoom(name: "Big")
            let small = try await fixture.sharedRoom(name: "Small")
            try await fixture.bobSends(300, prefix: "big", in: big)
            try await fixture.bobSends(40, prefix: "small", in: small)
            try await fixture.syncer.sync(limit: 5)
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            let fetch = HistoryFetch(parts: Self.parts(fixture, board: board))
            let before = try await board.progress()

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let after = try await board.progress()

            // Assert
            #expect(before.state == .running)
            #expect(Set(before.conversations.map(\.room)) == [big, small])
            #expect(before.conversations.allSatisfy { $0.status == .notStarted })
            #expect(stop == .finished)
            #expect(after.state == .complete)
            #expect(after.conversations.allSatisfy { $0.status == .done && $0.beginning == .reached(.roomStart) })
            #expect(after.fractionDone == 1)
        }
    }

    /// A conversation that fails six times in a row is "failed" on the board with the reason, and Retry clears it, wakes
    /// the loop and pages it again at once. Fails if the failure were not shown, or Retry did nothing until the next
    /// launch.
    @Test func aFailedConversationIsShownAndRetryPagesItAgain() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Failing")
            try await fixture.bobSends(30, prefix: "x", in: room)
            try await fixture.syncer.sync(limit: 5)
            let attempts = Shared(0)
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            let fetch = HistoryFetch(
                parts: Self.parts(fixture, board: board) { _ in
                    attempts.withLock { $0 += 1 }
                    return .storeFailed(.busy)
                })
            let loop = HistoryFetchLoop(fetch: fetch, wakeups: TrackedFanOut<Void>(buffering: .bufferingNewest(1)), time: fixture.time)
            let run = fixture.time.activity.root("historyFetch.test") {
                try? await loop.run(liveness: LivenessReporter(loop: HistoryFetchLoop.name))
            }
            await fixture.net.advance(by: .seconds(2 * 3_600), step: .seconds(10))
            _ = await fixture.time.activity.idle()
            let failed = try await board.progress()
            let failedAttempts = attempts.withLock { $0 }

            // Act
            board.retry(room)
            _ = await fixture.time.activity.idle()
            let retried = attempts.withLock { $0 }
            run.cancel()
            await run.value

            // Assert
            #expect(failedAttempts == HistoryFetch.failureLimit)
            #expect(failed.conversations.first?.status == .failed(.storage))
            #expect(failed.state == .complete)
            #expect(retried == HistoryFetch.failureLimit + 1)
        }
    }

    /// A history page's commit lets announced live work go first (`WriteUrgency`): while a live commit is announced the
    /// page is fetched but not stored; once it ends, the page is stored and the room reaches its start. Fails if the
    /// history page took the writer while live work waited for it.
    @Test func aHistoryPageCommitWaitsWhileLiveWorkIsAnnounced() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Live first")
            try await fixture.bobSends(30, prefix: "l", in: room)
            try await fixture.syncer.sync(limit: 5)
            let urgent = fixture.writer.urgency.begin()
            let fetch = HistoryFetch(parts: Self.parts(fixture))
            let done = Shared<HistoryFetchStop?>(nil)

            // Act
            let run = fixture.time.activity.root("test.fetch") {
                let stop = await fetch.drain()
                done.withLock { $0 = stop }
            }
            for _ in 0..<8 {
                await fixture.time.activity.quiescent()
                await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
            }
            _ = await fixture.time.activity.idle()
            let requestsWhileHeld = try await fixture.fabricRequests(startingWith: "/messages")
            let reachWhileHeld = try await Self.searched([room], fixture)[room]
            urgent.end()
            let stop = try await Self.finish(run, done, fixture)
            let reach = try await Self.searched([room], fixture)[room]

            // Assert
            #expect(requestsWhileHeld == 1, "\(requestsWhileHeld)")
            #expect(reachWhileHeld.map { if case .notDownloaded = $0 { true } else { false } } == true)
            #expect(stop == .finished)
            #expect(reach == .all(.roomStart))
        }
    }

    /// People: once every conversation has its recent messages, the sync asks for the whole member list of conversations
    /// whose list is partial (marked so here, as a lazily loaded large room's is), at most two at a time, and never before
    /// the recent pages (five rooms, so some pages start after others ended); a room asked is not asked again, and the
    /// next rooms follow once the first asks are no longer new. Fails if members were asked before the recent tier ended,
    /// more than two at once, or a room twice.
    @Test func memberListsFollowTheRecentPagesTwoAtATime() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for name in ["People One", "People Two", "People Three", "People Four", "People Five"] {
                let room = try await fixture.sharedRoom(name: name)
                try await fixture.bobSends(30, prefix: name, in: room)
                rooms.append(room)
            }
            try await fixture.syncer.sync(limit: 5)
            let marked = rooms
            try await fixture.write { txn throws(StoreFailure) in
                for room in marked {
                    if case .interned(let nid) = try txn.lookup(room) {
                        try txn.execute(PartialMembersWrite.mark, nid, effect: .bookkeeping)
                    }
                }
            }
            let partial = try await fixture.read { snapshot throws(StoreFailure) in try HistoryMemberPlan.read(in: snapshot) }.partial
            let log = Shared<[String]>([])
            let controller = fixture.controller
            let fetch = HistoryFetch(
                parts: Self.parts(
                    fixture,
                    paging: { demand in
                        if case .historyFetch(let room) = demand {
                            log.withLock { $0.append("page \(room.rawValue)") }
                        }
                        return await controller.paginate(demand)
                    },
                    loadMembers: { room in log.withLock { $0.append("members \(room.rawValue)") } }))

            // Act
            _ = try await Self.drainToEnd(fetch, fixture)
            let first = log.withLock { $0 }
            await fixture.net.advance(by: .seconds(6), step: .seconds(1))
            _ = try await Self.drainToEnd(fetch, fixture)
            let second = log.withLock { $0 }
            let firstMembers = first.filter { $0.hasPrefix("members ") }
            let lastPage = first.lastIndex { $0.hasPrefix("page ") } ?? -1
            let firstAsk = first.firstIndex { $0.hasPrefix("members ") } ?? -1
            let allMembers = second.filter { $0.hasPrefix("members ") }

            // Assert
            #expect(Set(partial) == Set(rooms))
            #expect(firstMembers.count == 2, "\(first)")
            #expect(firstAsk > lastPage, "\(first)")
            #expect(allMembers.count == 4 && Set(allMembers).count == 4, "\(second)")
        }
    }

    /// While a call is active the sync starts no page; when it ends, the sync goes on and completes the room. Fails if
    /// a page went out during the call, or the sync never resumed after it.
    @Test func noPageStartsDuringACall() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Call")
            try await fixture.bobSends(30, prefix: "c", in: room)
            try await fixture.syncer.sync(limit: 5)
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            board.setCallActive(true)
            let fetch = HistoryFetch(parts: Self.parts(fixture, board: board))
            let done = Shared<HistoryFetchStop?>(nil)

            // Act
            let run = fixture.time.activity.root("test.fetch") {
                let stop = await fetch.drain()
                done.withLock { $0 = stop }
            }
            for _ in 0..<8 {
                await fixture.time.activity.quiescent()
                await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
            }
            _ = await fixture.time.activity.idle()
            let requestsDuringCall = try await fixture.fabricRequests(startingWith: "/messages")
            board.setCallActive(false)
            let stop = try await Self.finish(run, done, fixture)
            let reach = try await Self.searched([room], fixture)[room]

            // Assert
            #expect(requestsDuringCall == 0)
            #expect(stop == .finished)
            #expect(reach == .all(.roomStart))
        }
    }

    /// On a limited connection (Low Data Mode, a phone's hotspot) every conversation still gets its recent page, one page
    /// at a time, then the sync pauses before older history and the board says why; a conversation the person asked for
    /// still gets its older pages. Fails if older history was fetched on a limited connection, pages ran at once, or the
    /// recent pages did not come.
    @Test func onALimitedConnectionOnlyRecentPagesComeOneAtATime() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for name in ["Metered One", "Metered Two", "Metered Three"] {
                let room = try await fixture.sharedRoom(name: name)
                try await fixture.bobSends(300, prefix: name, in: room)
                rooms.append(room)
            }
            try await fixture.syncer.sync(limit: 5)
            let flights = Shared(PageFlights())
            let controller = fixture.controller
            let board = HistorySyncBoard(readers: fixture.readers, running: true)
            let fetch = HistoryFetch(
                parts: Self.parts(
                    fixture, board: board, network: FixedNetwork(cost: .limited),
                    paging: { demand in
                        guard case .historyFetch(let room) = demand else {
                            return nil
                        }
                        flights.withLock { $0.start(room) }
                        let result = await controller.paginate(demand)
                        flights.withLock { $0.end(room) }
                        return result
                    }))

            // Act
            let stop = try await Self.drainToEnd(fetch, fixture)
            let paused = try await board.progress()
            let afterRecent = flights.withLock { $0 }
            let reach = try await Self.searched(rooms, fixture)
            board.ask(rooms[0])
            let askedStop = try await Self.drainToEnd(fetch, fixture)
            let asked = try await Self.searched([rooms[0]], fixture)[rooms[0]]

            // Assert
            #expect(stop == .paused(.limitedConnection))
            #expect(paused.state == .paused(.limitedConnection))
            #expect(afterRecent.started == 3 && afterRecent.most == 1, "\(afterRecent)")
            #expect(rooms.allSatisfy { if case .back = reach[$0] { true } else { false } }, "\(reach)")
            #expect(askedStop == .paused(.limitedConnection))
            #expect(asked == .all(.roomStart))
        }
    }

    // MARK: - Support

    /// The fetch's parts over the fixture: its readers, the controller (or `paging`), a Mac on mains, a disk (unknown free
    /// space unless given), the manual clocks.
    static func parts(
        _ fixture: HistoryFixture, board: HistorySyncBoard? = nil, disk: any HistoryFetchDisk = FixedDisk(free: nil),
        network: any HistoryFetchNetwork = FixedNetwork(cost: .normal), paging: (@Sendable (PaginationDemand) async -> PaginationResult?)? = nil,
        loadMembers: (@Sendable (RoomId) async -> Void)? = nil
    ) -> HistoryFetchParts {
        let controller = fixture.controller
        return HistoryFetchParts(
            readers: fixture.readers, paging: paging ?? { await controller.paginate($0) }, power: MainsPower(), disk: disk, network: network,
            time: fixture.time, board: board, loadMembers: loadMembers)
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

private enum HistoryThreadReplies: StoreQuery {
    case ofRoot

    typealias Bindings = String
    typealias Row = String

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        """
        SELECT reply.event_id FROM event_ref AS root
        JOIN thread_item AS i ON i.root_nid = root.event_nid
        JOIN event_ref AS reply ON reply.event_nid = i.event_nid
        WHERE root.event_id = ? ORDER BY i.order_key
        """
    }
}

/// The pages a test's gate holds: which rooms are in flight now, how many started, the most at once, and whether one
/// room ever had two at once.
struct PageFlights: Sendable {
    /// Rooms in flight now (a room appears twice if it had two pages at once).
    var now: [RoomId] = []
    /// Pages started.
    var started = 0
    /// The most in flight at once.
    var most = 0
    /// Whether a room had two pages in flight at once.
    var twoOfOneRoom = false

    /// A page of `room` starts.
    mutating func start(_ room: RoomId) {
        twoOfOneRoom = twoOfOneRoom || now.contains(room)
        now.append(room)
        started += 1
        most = max(most, now.count)
    }

    /// A page of `room` passed the gate.
    mutating func end(_ room: RoomId) {
        if let index = now.firstIndex(of: room) {
            now.remove(at: index)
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

/// A disk with this much free space (nil: not readable).
struct FixedDisk: HistoryFetchDisk {
    /// The free bytes.
    let free: Int64?

    /// The free bytes.
    func freeBytes() -> Int64? {
        free
    }
}

/// A connection of a fixed cost.
struct FixedNetwork: HistoryFetchNetwork {
    /// The cost.
    let value: NetworkCost

    /// A connection that always costs `cost`.
    init(cost: NetworkCost) {
        value = cost
    }

    /// The cost.
    func cost() -> NetworkCost {
        value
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

/// Marks a room's member list partial, not loaded yet (`member_coverage` 1, `UnknownReason.notYetLoaded`), as a lazily
/// loaded large room's is after its first sync.
private enum PartialMembersWrite: StoreStatement {
    /// The update.
    case mark

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET member_coverage = 1, member_partial_reason = 1 WHERE room_nid = ?" }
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
