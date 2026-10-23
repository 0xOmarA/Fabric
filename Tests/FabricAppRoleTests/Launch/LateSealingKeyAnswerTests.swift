import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// The custody retry on a late Keychain answer (EI 1.6: "retries happen on NSWorkspace session unlock and wake, on the
/// user's Allow access action, and when the outstanding call returns. There is no timer loop."), through the production
/// composition (`AppScene`).
///
/// The scene has no other process, no system events and no safety pass within the test, so the only thing that can wake
/// an account blocked on custody is the custodian's late-answer announcement; the W13.1 round 6 cell of
/// `nonOwnerProcessIssuesNoSyncRequests` (C55) failed exactly here, with the agent stopped and the app's launch read past
/// its 50 ms deadline.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct LateSealingKeyAnswerTests {
    /// The app's launch read of the sealing key is held past its deadline, so the account is observed blocked on custody;
    /// once the outstanding read answers, the app runs custody again and owns the account with nothing else waking it.
    @Test(.timeLimit(.minutes(1)))
    func lateSealingKeyAnswerRetriesCustodyAndOwnsTheAccount() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let item = scene.namespace.sealingKeyItem(account.key)
        scene.keychain.holdReads(of: item)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let coordinator = try #require(composition.process?.runtime.coordinator)
        let blocked = await Self.firstState(of: account.key, on: coordinator) { $0 == .observing(.blocked(.custody)) }

        // Act
        scene.keychain.openReads(of: item)
        let owned = await Self.firstState(of: account.key, on: coordinator) { state in
            if case .owning = state {
                return true
            }
            return false
        }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(blocked == .observing(.blocked(.custody)))
        #expect(Self.isOwning(owned))
        #expect(end == .quit)
    }

    /// The first state of `account` on `coordinator`, its current one included, that `wanted` accepts; the test's time
    /// limit ends a wait for a state that never comes.
    static func firstState(
        of account: AccountKey, on coordinator: OwnershipCoordinator, _ wanted: (OwnershipState) -> Bool
    ) async -> OwnershipState? {
        let changes = coordinator.stateChanges()
        let current = await coordinator.state(of: account)
        if wanted(current) {
            return current
        }
        for await change in changes where change.account == account && wanted(change.state) {
            return change.state
        }
        return nil
    }

    /// Whether `state` is owning.
    static func isOwning(_ state: OwnershipState?) -> Bool {
        guard case .owning = state else {
            return false
        }
        return true
    }
}
