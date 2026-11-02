import FabricAPI
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The guest tests' "keeps syncing" oracle, `GuestRun.waitForSync(after:)`, at the phase that once decided it by
/// milliseconds: the mark taken while a long poll is in flight, so only the next poll can satisfy it. The proxy ends long
/// polls on its virtual clock and holds their answers until the test releases them, so the test reaches that phase by
/// the proxy's events, never by reading its log on a clock.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct GuestSyncOracleIntegrationTests {
    /// The guest's first long poll is held at the proxy, so it is still in flight when the mark is taken, and is answered
    /// 200 before the oracle runs; the next long poll's answer is held at its first byte, as a slow server would, until
    /// the test releases it. The oracle counts that next poll, the first `/sync` after the mark, never the straddling one,
    /// and its bound covers the rest of one long poll and the whole next one, each given the engine's first-byte deadline
    /// for the server timeout the engine asked for (a bound of two server timeouts, 60 s, would not).
    @Test func markTakenWhileALongPollIsHeldStillSeesTheGuestSyncing() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed), longPolls: .proxyClock) { scenario in
            // Arrange
            let proxy = scenario.proxy
            try await proxy.addRule(GuestSyncPhase.longPolls(), .hold(name: "straddling", until: .release), times: 1)
            let run = try await GuestRun.start(scenario)
            try await proxy.awaitParked(.exactly(1))
            let mark = try await proxy.logMark()
            let straddling = try #require(try await GuestSyncPhase.held(before: mark, in: proxy))
            try await proxy.addRule(GuestSyncPhase.longPolls(of: run.tokenText), .hold(name: "next", until: .release), times: 1)
            let releasedStraddling = try await GuestSyncPhase.answer(held: "straddling", in: proxy)
            try await proxy.awaitParked(.exactly(1))
            let straddlingEnd = try await proxy.finishedLog(since: straddling.index) { $0.index == straddling.index }.first
            let next = try #require(try await proxy.log(since: mark).first { $0.path == GuestRun.syncPath && $0.accessToken == run.tokenText })
            let releasedNext = try await GuestSyncPhase.answer(held: "next", in: proxy)

            // Act
            let answered = try await run.waitForSync(after: mark)
            await run.stop()

            // Assert
            #expect(straddling.index < mark)
            #expect(straddling.progress == .inFlight)
            #expect(straddling.accessToken == run.tokenText)
            #expect(releasedStraddling == 1)
            #expect(straddlingEnd?.status == 200)
            #expect(releasedNext == 1)
            #expect(answered.index >= mark)
            #expect(answered.index == next.index)
            #expect(answered.faults == ["hold", "virtual_long_poll"])
            #expect(answered.query["timeout"] == GuestSyncPhase.longPollTimeout)
            #expect(GuestRun.syncWait >= GuestSyncPhase.firstByteDeadline(of: answered) * 2)
        }
    }
}

/// Where the guest's sync loop stands in the proxy log, and the proxy steps that move it on.
enum GuestSyncPhase {
    /// The `timeout` query parameter of a long poll, in milliseconds.
    static let longPollTimeout = String(GuestRun.pollTimeout.components.seconds * 1000)

    /// The long polls of `token`, or of every account before the guest has one (only the guest syncs through the
    /// proxy): a `/sync` with `since` and the engine's server timeout.
    static func longPolls(of token: String? = nil) -> ProxyMatch {
        ProxyMatch(path: "^\(GuestRun.syncPath)$", since: .present, token: token, query: ["timeout": longPollTimeout])
    }

    /// The `/sync` a hold rule caught that reached the proxy before log position `mark`, as the proxy shows it now.
    static func held(before mark: Int, in proxy: FaultProxy) async throws -> ProxyLogEntry? {
        try await proxy.log().first { $0.index < mark && $0.path == GuestRun.syncPath && $0.faults.contains("hold") }
    }

    /// Answers the long poll parked at the proxy whose answer the hold `hold` keeps: moves the proxy's clock past the
    /// poll's server timeout, so a poll the server had no news for gets its empty answer (one it had news for reached
    /// the hold already), waits until the hold keeps that answer, and releases it; how many answers that released. The
    /// poll must be parked before the call (`awaitParked`), so its timeout is on the clock this advance moves.
    static func answer(held hold: String, in proxy: FaultProxy) async throws -> Int {
        try await proxy.advanceClock(by: GuestRun.pollTimeout)
        try await proxy.awaitPending(.holdsNamed(hold), .exactly(1))
        return try await proxy.release(name: hold)
    }

    /// The longest the engine waits for the first byte of `entry`'s long poll, at the server timeout it asked for.
    static func firstByteDeadline(of entry: ProxyLogEntry) -> Duration {
        let timeout = entry.query["timeout"].flatMap(Int.init) ?? 0
        return TimeoutProfile.longPoll(serverTimeout: .milliseconds(timeout), attempt: 0).firstByteDeadline
    }
}
