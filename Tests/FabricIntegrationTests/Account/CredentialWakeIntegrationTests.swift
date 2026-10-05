import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestScratchTesting
import Testing

/// FabricAccount's `CredentialStore` wired into FabricNet's `RequestCoordinator` (EI 1.10, ES 1.3.7): a request
/// that needs a token while the keychain is locked waits without spinning, and the unlock, which makes the same
/// credential generation readable again without any commit, sends it exactly once (C56, C99).
@Suite(.scratchDirectory)
struct CredentialWakeIntegrationTests {
    /// With the sealing key unavailable a required-token read issues no request and reads the store once, also
    /// after 300 ms of real time in which a request spinning on replayed or repeated generations would read again
    /// and again; when the custody check publishes the key at the unchanged generation the request goes out once,
    /// with the stored token, after exactly one more read.
    @Test(.timeLimit(.minutes(1)))
    func lockedKeychainHoldsRequestWithoutSpinningAndUnlockSendsItOnceWithTheToken() async throws {
        // Arrange
        let fixture = try await CredentialWakeFixture.make(token: "syt_wake", generation: 5)
        fixture.keychain.set(.locked)
        let lockedVerdict = await fixture.custody.check(fixture.account, deadline: .launch)

        // Act
        let woken = try await fixture.readFollowingSealingKey { () async throws -> WakeObservation in
            try await Task.sleep(for: .milliseconds(300))
            let readsWhileLocked = fixture.counted.reads
            let requestsWhileLocked = fixture.transport.requests.count
            fixture.keychain.set(.unlocked)
            return WakeObservation(
                readsWhileLocked: readsWhileLocked, requestsWhileLocked: requestsWhileLocked,
                unlockedVerdict: await fixture.custody.check(fixture.account, deadline: .launch))
        }
        let requests = fixture.transport.requests
        let reads = fixture.counted.reads
        await fixture.release()

        // Assert
        #expect(lockedVerdict == .waitingForKey(.interactionRequired))
        #expect(woken.observed.readsWhileLocked == 1)
        #expect(woken.observed.requestsWhileLocked == 0)
        guard case .usable = woken.observed.unlockedVerdict else {
            Issue.record("expected the unlocked check to find the store usable, got \(woken.observed.unlockedVerdict)")
            return
        }
        #expect(woken.outcome == .received)
        #expect(requests.map(\.authorization) == [.bearer(AccessToken("syt_wake"))])
        #expect(reads == 2)
    }
}

/// What the wake test saw around the unlock.
private struct WakeObservation: Sendable {
    /// Token reads before the unlock.
    let readsWhileLocked: Int
    /// Requests on the wire before the unlock.
    let requestsWhileLocked: Int
    /// The custody check's verdict after the unlock.
    let unlockedVerdict: CustodyVerdict
}
