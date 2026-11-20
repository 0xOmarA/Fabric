import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Yields as the sync engine meets them (DC 6.3 step 5; backbone 3.3; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-04).
/// Single-process variants: the engine's stop is set directly, as the owner's runtime sets it at a yield; the
/// two-process BB-A33 runs in W10.3. The oracle is the requests the engine under test issued (a recording sender
/// in front of the coordinator) and the store. The arrange's `syncOnce` stops its engine before that engine sends
/// another request, and the proxy's faults match only a fresh engine's first request, the `timeout=0` request
/// (DC 6.3 step 3), which no long poll is. The proxy runs on its virtual clock, so no long poll it holds ends by
/// itself and a throttled body moves only when the test advances that clock.
@Suite(.scratchDirectory)
struct SyncEngineYieldTests {
    /// A yield while the request has received no byte (black-holed by the proxy) cancels it at once: the engine
    /// returns without the test moving any clock, the stored position is unchanged and no further request is issued.
    @Test
    func yieldBeforeFirstByteCancelsAtOnce() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Yield")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            try await Self.blackHoleFreshEngineRequest(fixture)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder), stop: stop)
            try await fixture.net.proxy.reached(.blackHoles, 1)
            let clockBefore = fixture.net.clocks.continuous.now

            // Act
            stop.request(.requested)
            let reason = try await task.value.get()
            let clockAfter = fixture.net.clocks.continuous.now
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }

            // Assert
            #expect(reason == .requested)
            #expect(clockAfter == clockBefore)
            #expect(after == position)
            #expect(recorder.syncs == [Self.freshEngineRequest(from: position)])
            await owner.release()
        }
    }

    /// A long poll of an earlier engine that reaches the proxy only after the engine under test was armed (the race
    /// a stopped engine's request in flight would make) neither takes the black hole nor counts as the engine's
    /// request: the late long poll is forwarded, the engine's own request is the one swallowed, the yield cancels it,
    /// and the engine issued that one request only. The synthetic late poll carries a marker that a zero delay rule
    /// tags in the proxy's log, so the oracle reads only the tagged entry and the black-holed one; an untagged long poll
    /// sent first stands for an earlier engine's real one, so every run holds an untagged entry after `mark`. A message
    /// newer than the stored position makes both answers available. The proxy holds them until after the engine
    /// yields, so their delivery cannot race the assertions.
    @Test
    func yieldBeforeFirstByteIgnoresPreviousEngineLongPollArrivingLate() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Late")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            _ = try await fixture.send("New since the previous position", to: room)
            try await Self.blackHoleFreshEngineRequest(fixture)
            try await Self.holdLateLongPolls(fixture)
            let mark = try await fixture.net.proxy.logMark()
            let untagged = try await Self.lateLongPoll(fixture, from: position, marking: .untagged)
            defer { untagged.cancel() }
            let earlier = try await Self.parkedArrival(fixture, since: mark, "the untagged late long poll") { $0.path == Self.syncPath }
            let late = try await Self.lateLongPoll(fixture, from: position, marking: .tagged)
            defer { late.cancel() }
            let tagged = try await Self.parkedArrival(fixture, since: mark, "the tagged late long poll") { $0.query[Self.lateLongPollMarkerName] != nil }
            try await fixture.net.proxy.awaitPending(.holdsNamed(Self.lateLongPollHold), .atLeast(2))
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder), stop: stop)
            let engines = try await Self.parkedArrival(fixture, since: mark, "the engine's first request") { entry in
                entry.path == Self.syncPath && entry.index != earlier.index && entry.index != tagged.index
            }

            // Act
            stop.request(.requested)
            let reason = try await task.value.get()
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
            let faults = try await fixture.net.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/sync" }.map(Self.ruleFaults)
                .filter { !$0.isEmpty }
            let released = try await fixture.net.proxy.release(name: Self.lateLongPollHold)
            late.cancel()
            untagged.cancel()
            _ = await late.result
            _ = await untagged.result

            // Assert
            #expect(earlier.query[Self.lateLongPollMarkerName] == nil && earlier.query["timeout"] == "30000", "the untagged late long poll: \(earlier)")
            #expect(released >= 2)
            #expect(Self.ruleFaults(of: engines) == ["black_hole"], "the engine's first request took the black hole: \(engines)")
            #expect(reason == .requested)
            #expect(after == position)
            #expect(faults == [[Self.lateLongPollTag], ["black_hole"]])
            #expect(recorder.syncs == [Self.freshEngineRequest(from: position)])
            await owner.release()
        }
    }

    /// A yield while the response is arriving (throttled by the proxy on its virtual clock) lets it finish: once the
    /// engine reported its first response bytes the stop is requested, the proxy clock then lets every remaining
    /// throttle step go, every unit commits, the newest message is placed, and the engine returns without requesting
    /// again.
    @Test
    func yieldWhileTheResponseFlowsFinishesItsLastUnitWithoutAnotherRequest() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Flowing")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            var sent: [EventId] = []
            for index in 0..<6 {
                sent.append(try await fixture.send(String(repeating: "x", count: 2_000) + " \(index)", to: room))
            }
            let last = try #require(sent.last)
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .throttle(bytesPerSecond: 2_000), times: 1)
            let observer = RecordingSyncObserver()
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder, observer: observer), stop: stop)
            await observer.untilByteReports(atLeast: 1)

            // Act
            stop.request(.requested)
            try await fixture.net.proxy.advanceClock(by: .seconds(120))
            let reason = try await task.value.get()
            let placed = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }

            // Assert
            #expect(reason == .requested)
            #expect(placed)
            #expect(recorder.syncs == [Self.freshEngineRequest(from: position)])
            #expect(!observer.committedUnits.isEmpty)
            await owner.release()
        }
    }

    /// The faults identifying the request, apart from the marks for virtual polling and holding the late replies.
    private static func ruleFaults(of entry: ProxyLogEntry) -> [String] {
        entry.faults.filter { $0 != "virtual_long_poll" && $0 != "hold" }
    }

    /// The name of the hold that keeps the two late long polls open at the proxy.
    private static let lateLongPollHold = "late long poll"

    /// Holds the two late long polls' answers at the proxy until the test releases them, so both stay open and parked
    /// while the engine under test is armed, whatever the server has for the account by then. Without it a poll from
    /// the stored position was answered at once whenever the server held anything newer for the account (2026-11-18,
    /// candidate c352f0dd71: both answered in 3 ms with 320 bytes, the server's first `timeout=0` ask from `since`
    /// already finding news), and the test then read an earlier engine's poll that had ended instead of one in flight.
    /// The engine's own first request asks the server not to wait (`timeout=0`), so the hold never takes it.
    private static func holdLateLongPolls(_ fixture: EngineFixture) async throws {
        try await fixture.net.proxy.addRule(
            ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "30000"]),
            .hold(name: lateLongPollHold, until: .release))
    }

    /// Black-holes the next `/sync` continuation that asks the server not to wait: the first request of a fresh
    /// engine, never the long poll an earlier engine of the test left on its way to the proxy.
    private static func blackHoleFreshEngineRequest(_ fixture: EngineFixture) async throws {
        try await fixture.net.proxy.addRule(
            ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .blackHole, times: 1)
    }

    /// The one request a fresh engine issues from `position`: an incremental request that asks the server not to
    /// wait, at its first computed deadline (DC 6.3 step 3).
    private static func freshEngineRequest(from position: SyncToken) -> RecordedSync {
        RecordedSync(since: position, serverTimeout: .zero, profile: .computed(attempt: 0))
    }

    /// The fault kind the proxy logs for the synthetic late long poll: a zero delay before forwarding, which
    /// changes nothing about the request and only names its log entry.
    private static let lateLongPollTag = "delay"

    /// The name of the query parameter that marks the synthetic late long poll.
    private static let lateLongPollMarkerName = "fabric_test_late_poll"

    /// The query parameter that marks the synthetic late long poll; the server ignores it, the tagging rule matches
    /// it, and no request of an engine carries it.
    private static let lateLongPollMarker = [lateLongPollMarkerName: "1"]

    /// The path of every `/sync` request.
    private static let syncPath = "/_matrix/client/v3/sync"

    /// The first request since `mark` that `selected` picks, once it reached the listener and the listener settled
    /// with every open request parked (nothing more happens at the proxy until the test acts), and records an issue when
    /// it was answered instead of parked.
    ///
    /// The wait is for that request, never for a count of the listener's: a count passed between two readings, or
    /// lowered by a request that ended meanwhile, never comes back, and only the runner's hang guard ended such a wait,
    /// after 300 s and with no sentence (2026-11-18).
    private static func parkedArrival(
        _ fixture: EngineFixture, since mark: Int, _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
        where selected: (ProxyLogEntry) -> Bool
    ) async throws -> ProxyLogEntry {
        let proxy = fixture.net.proxy
        var change = try await proxy.pendingMarked().mark
        var arrived = try await proxy.log(since: mark).first(where: selected)
        while arrived == nil {
            change = try await proxy.awaitChange(since: change)
            arrived = try await proxy.log(since: mark).first(where: selected)
        }
        let index = try #require(arrived, sourceLocation: sourceLocation).index
        try await proxy.awaitParked(.everyOpenRequest)
        let log = try await proxy.log(since: mark)
        let entry = try #require(log.first { $0.index == index }, "\(what) in the proxy's log", sourceLocation: sourceLocation)
        // An issue, not a stop: the test goes on to stop its engine and end its polls, so nothing is left running.
        #expect(
            entry.progress == .inFlight,
            "\(what) was answered (status \(entry.status.map(String.init) ?? "none")) instead of parking at the proxy; since the mark: \(log)",
            sourceLocation: sourceLocation)
        return entry
    }

    /// Sends Alice's 30 s long poll from `position` through the proxy in a task the caller cancels, as the request
    /// of an engine that was stopped before the proxy read it. A tagged poll first gets a rule that tags exactly
    /// it in the proxy's log (`lateLongPollTag`), so it is told apart from the real long poll an earlier engine may
    /// send; an untagged one looks to the proxy just like that real long poll.
    private static func lateLongPoll(
        _ fixture: EngineFixture, from position: SyncToken, marking: LatePollMarking
    ) async throws -> Task<Void, any Error> {
        var query = ["since": position.rawValue, "timeout": "30000"]
        switch marking {
        case .tagged:
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: lateLongPollMarker.merging(["timeout": "30000"]) { $1 }),
                .delay(.zero, at: .request), times: 1)
            query.merge(lateLongPollMarker) { $1 }
        case .untagged:
            break
        }
        let client = HarnessHTTP(baseURL: fixture.net.proxy.url)
        let request = RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: query)
        let token = fixture.net.alice.accessToken
        return Task { _ = try await client.send(request, bearer: token) }
    }
}

/// Whether a synthetic late long poll is tagged in the proxy's log or looks like any engine's long poll.
private enum LatePollMarking {
    /// Carries the marker query parameter, so the proxy logs it with `lateLongPollTag`.
    case tagged
    /// Carries no marker: the proxy logs it with no fault, as it logs an earlier engine's real long poll.
    case untagged
}
