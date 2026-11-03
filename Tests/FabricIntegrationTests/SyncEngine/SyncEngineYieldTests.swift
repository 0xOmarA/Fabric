import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Yields as the sync engine meets them (DC 6.3 step 5; backbone 3.3; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-04).
/// Single-process variants: the engine's stop is set directly, as the owner's runtime sets it at a yield; the
/// two-process BB-A33 runs in W10.3. The oracle is the requests the engine under test issued (a recording sender
/// in front of the coordinator) and the store, never the proxy's per-token totals: the arrange's `syncOnce` stops
/// its engine while that engine's 30 s long poll may still be on its way to the proxy, and such a cancelled request
/// can be counted, or swallowed by a black hole meant for the engine under test, after the test read the counters.
/// The proxy's faults therefore match only the engine under test's first request, the `timeout=0` request a fresh
/// engine issues (DC 6.3 step 3), which the earlier engine's long poll never is.
@Suite(.scratchDirectory)
struct SyncEngineYieldTests {
    /// A yield while the request has received no byte (black-holed by the proxy) cancels it at once: the engine
    /// returns within a second, the stored position is unchanged and no further request is issued.
    @Test(.engineGate(.shared), .timeLimit(.minutes(3)))
    func yieldBeforeFirstByteCancelsAtOnce() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Yield")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            try await Self.blackHoleFreshEngineRequest(fixture)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(sender: recorder), stop: stop)
            try await eventually("the proxy swallows the request") { try await fixture.net.proxy.pending().blackHoles == 1 }

            // Act
            let yieldedAt = ContinuousClock.now
            stop.request(.requested)
            let reason = try await task.value
            let elapsed = ContinuousClock.now - yieldedAt
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }

            // Assert
            #expect(reason == .requested)
            #expect(elapsed < .seconds(1))
            #expect(after == position)
            #expect(recorder.syncs == [Self.freshEngineRequest(from: position)])
            await owner.release()
        }
    }

    /// The earlier engine's long poll reaching the proxy only after the engine under test was armed (the race that
    /// made `yieldBeforeFirstByteCancelsAtOnce` count two requests) neither takes the black hole nor counts as the
    /// engine's request: the late long poll is forwarded, the engine's own request is the one swallowed, the yield
    /// cancels it, and the engine issued that one request only. The synthetic late poll carries a marker that a
    /// zero delay rule tags in the proxy's log, so the oracle reads only the tagged entry and the black-holed one:
    /// the arrange's own engine may still send its real long poll at any moment, and that untagged entry is ignored.
    /// An untagged long poll sent first stands for that real one, so every run holds an untagged entry after `mark`.
    /// The listener ends long polls on its own clock and marks each it answers so (`virtual_long_poll`); that mark is
    /// the listener's, not the test's, so the oracle leaves it out.
    @Test(.engineGate(.shared), .timeLimit(.minutes(3)))
    func yieldBeforeFirstByteIgnoresPreviousEngineLongPollArrivingLate() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Late")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            try await Self.blackHoleFreshEngineRequest(fixture)
            let mark = try await fixture.net.proxy.log().last.map { $0.index + 1 } ?? 0
            let untagged = try await Self.lateLongPoll(fixture, from: position, marking: .untagged)
            try await eventually("an untagged long poll reaches the proxy") {
                try await fixture.net.proxy.log(since: mark).contains { $0.path == "/_matrix/client/v3/sync" && Self.ruleFaults(of: $0).isEmpty }
            }
            let late = try await Self.lateLongPoll(fixture, from: position, marking: .tagged)
            try await eventually("the late long poll reaches the proxy") {
                try await fixture.net.proxy.log(since: mark).contains { $0.faults.contains(Self.lateLongPollTag) }
            }
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(sender: recorder), stop: stop)
            try await eventually("the proxy swallows a request") { try await fixture.net.proxy.pending().blackHoles == 1 }

            // Act
            stop.request(.requested)
            let reason = try await task.value
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
            let faults = try await fixture.net.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/sync" }.map(Self.ruleFaults)
                .filter { !$0.isEmpty }
            late.cancel()
            untagged.cancel()
            _ = await late.result
            _ = await untagged.result

            // Assert
            #expect(reason == .requested)
            #expect(after == position)
            #expect(faults == [[Self.lateLongPollTag], ["black_hole"]])
            #expect(recorder.syncs == [Self.freshEngineRequest(from: position)])
            await owner.release()
        }
    }

    /// The faults the test's rules applied to `entry`: its faults without the listener's own long-poll mark.
    private static func ruleFaults(of entry: ProxyLogEntry) -> [String] {
        entry.faults.filter { $0 != "virtual_long_poll" }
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

    /// The query parameter that marks the synthetic late long poll; the server ignores it, the tagging rule matches
    /// it, and no request of an engine carries it.
    private static let lateLongPollMarker = ["fabric_test_late_poll": "1"]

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
