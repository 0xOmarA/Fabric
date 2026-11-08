import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// FabricAccount's `CredentialStore` wired into FabricNet's `RequestCoordinator` (EI 1.10, ES 1.3.7): a request
/// that needs a token while the keychain is locked waits without spinning, and the unlock, which makes the same
/// credential generation readable again without any commit, sends it exactly once (C56, C99). Custody, the
/// coordinator and the test's tasks share one manual time source, so no verdict depends on how fast the keychain
/// answers and "without spinning" is a count read once everything waits.
@Suite(.scratchDirectory)
struct CredentialWakeIntegrationTests {
    /// With the sealing key unavailable a required-token read issues no request and reads the store exactly once:
    /// once the read and the sealing-key follower both wait (the time source settled), a request spinning on replayed
    /// or repeated generations would have read again or would never wait. When the custody check publishes the key at
    /// the unchanged generation the request goes out once, with the stored token, after exactly one more read, and no
    /// timer is left on the clocks.
    @Test
    func lockedKeychainParksTheRequestAndTheUnlockSendsItOnceWithTheToken() async throws {
        // Arrange
        let fixture = try await CredentialWakeFixture.make(token: "syt_wake", generation: 5)
        fixture.keychain.set(.locked)
        let lockedVerdict = await fixture.custody.check(fixture.account, deadline: .launch)
        let read = fixture.startRead()
        await fixture.counted.firstUnavailableRead()
        let follower = fixture.startFollowing()
        await fixture.time.settle()
        let readsWhileLocked = fixture.counted.reads
        let requestsWhileLocked = fixture.transport.requests.count

        // Act
        fixture.keychain.set(.unlocked)
        let unlockedVerdict = await fixture.custody.check(fixture.account, deadline: .launch)
        let outcome = await read.value
        await fixture.time.settle()
        let requests = fixture.transport.requests
        let reads = fixture.counted.reads
        let sleepers = fixture.time.sleeperCount
        follower.cancel()
        await follower.value
        await fixture.release()

        // Assert
        #expect(lockedVerdict == .waitingForKey(.interactionRequired))
        #expect(readsWhileLocked == 1)
        #expect(requestsWhileLocked == 0)
        guard case .usable = unlockedVerdict else {
            Issue.record("expected the unlocked check to find the store usable, got \(unlockedVerdict)")
            return
        }
        #expect(outcome == .received)
        #expect(requests.map(\.authorization) == [.bearer(AccessToken("syt_wake"))])
        #expect(reads == 2)
        #expect(sleepers == 0)
    }
}
