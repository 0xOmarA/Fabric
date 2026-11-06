import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The encryption scenario's own clocks (docs/TESTING.md 2, Servers): its proxy listener delays Fabric's requests on
/// the listener's virtual clock, so a delay a test sets there is a wait only the test ends, never one on real time.
@Suite(.scratchDirectory)
struct EncryptionScenarioClockTests {
    /// How long the listener holds the delayed request: an hour, far longer than any test may run, so only an advance of
    /// the listener's clock can end it.
    private static let delay = Duration.seconds(3600)

    /// Alice's `/sync` is delayed an hour at the listener before it is forwarded. It waits there with exactly the hour
    /// left while the test reads it, and the device's sync returns once the test advances the listener's clock by that
    /// hour, after which nothing sleeps on it. Level L1 (tuwunel).
    @Test
    func requestDelayedAtTheListenerWaitsUntilTheTestAdvancesItsClockByTheDelay() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            guard scenario.proxy.clock == .virtual else {
                Issue.record("the scenario's listener runs on the \(scenario.proxy.clock.rawValue) clock")
                return
            }
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$"), .delay(Self.delay, at: .request), times: 1)
            let device = scenario.device
            async let synced = device.sync()
            let delayed = try await scenario.proxy.awaitPending(.waiting, .exactly(1))

            // Act
            try await scenario.proxy.advanceClock(by: Self.delay)
            _ = try await synced

            // Assert
            #expect(delayed.waitingMilliseconds == [3_600_000])
            #expect(try await scenario.proxy.pending().waitingMilliseconds.isEmpty)
        }
    }
}
