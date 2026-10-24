import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The guest tests' "keeps syncing" oracle, `GuestRun.waitForSync(after:)`, at the phase that once decided it by
/// milliseconds: the mark taken just after a long poll began, so only the next poll can satisfy it.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(5)))
struct GuestSyncOracleIntegrationTests {
    /// The mark falls right after the guest's long poll reached the proxy (still in flight when the mark is read), and the
    /// next long poll's answer is held back a third of a poll at its first byte, inside the engine's first-byte deadline,
    /// as a slow server would: the oracle still finds that delayed answer, the first one after the mark, about 70 s after
    /// it, while the straddling poll never counts. A wait bounded by two server timeouts (60 s) ends before it.
    @Test func markTakenJustAfterALongPollBeganStillSeesTheGuestSyncing() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let run = try await GuestRun.start(scenario)
            let straddling = try await GuestSyncPhase.longPollInFlight(of: run)
            let mark = try await scenario.proxy.logMark()
            let atMark = try await GuestSyncPhase.entry(straddling.index, in: scenario)
            try await scenario.proxy.addRule(
                ProxyMatch(path: "^\(GuestRun.syncPath)$", since: .present, token: run.tokenText),
                .delay(GuestRun.pollTimeout / 3, at: .firstByte), times: 1)

            // Act
            let answered = try await run.waitForSync(after: mark)
            await run.stop()

            // Assert
            #expect(straddling.index < mark)
            #expect(atMark?.progress == .inFlight)
            #expect(answered.index >= mark)
            #expect(answered.faults == ["delay"])
            #expect(answered.query["timeout"] == GuestSyncPhase.longPollTimeout)
        }
    }
}

/// Where the guest's sync loop stands in the proxy log.
enum GuestSyncPhase {
    /// The `timeout` query parameter of a long poll, in milliseconds.
    static let longPollTimeout = String(GuestRun.pollTimeout.components.seconds * 1000)

    /// Waits until a long poll of `run`'s guest reaches the proxy and returns it while it is still in flight: the moment
    /// just after a poll began, within one log reading of its arrival. A poll already in flight at the first reading may
    /// have begun any time before, so it is skipped and the next one awaited.
    static func longPollInFlight(of run: GuestRun) async throws -> ProxyLogEntry {
        let proxy = run.scenario.proxy
        let token = run.tokenText
        let skipped = try await newestLongPoll(of: token, in: proxy)
        return try await eventuallyFinds("a new long poll of the guest in flight", timeout: GuestRun.syncWait, interval: .milliseconds(5)) {
            guard let newest = try await newestLongPoll(of: token, in: proxy), skipped.map({ newest.index > $0.index }) ?? true, newest.progress == .inFlight else {
                return nil
            }
            return newest
        }
    }

    /// The newest `/sync` with `token` when it is a long poll (`since` and the engine's server timeout).
    private static func newestLongPoll(of token: String, in proxy: FaultProxy) async throws -> ProxyLogEntry? {
        let newest = try await proxy.log().last { $0.path == GuestRun.syncPath && $0.accessToken == token }
        guard let newest, newest.query["timeout"] == longPollTimeout, newest.query["since"] != nil else {
            return nil
        }
        return newest
    }

    /// The log entry at `index` as the proxy shows it now.
    static func entry(_ index: Int, in scenario: GuestScenario) async throws -> ProxyLogEntry? {
        try await scenario.proxy.log(since: index).first { $0.index == index }
    }
}
