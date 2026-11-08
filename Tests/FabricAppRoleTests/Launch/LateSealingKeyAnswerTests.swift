import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The custody retry on a late Keychain answer (EI 1.6: "retries happen on NSWorkspace session unlock and wake, on the
/// user's Allow access action, and when the outstanding call returns. There is no timer loop."), through the production
/// composition (`AppScene`) on its manual clock.
///
/// The scene has no other process, no system events and no safety pass within the test (no clock moves but the launch
/// deadlines the test passes), so the only thing that can wake an account blocked on custody is the custodian's
/// late-answer announcement. The launch path's Keychain reads (the window's surface first, the coordinator's custody check
/// last, each bounded by the 50 ms launch deadline, `KeychainDeadline.launch`) see their deadline pass only when the test
/// moves the clock by exactly 50 ms after a read parked on it; the W13.1 round 6 cell of the deleted
/// `nonOwnerProcessIssuesNoSyncRequests` failed where load did the same by chance.
@MainActor
@Suite(.scratchDirectory)
struct LateSealingKeyAnswerTests {
    /// The launch deadline of a Keychain read.
    static let launchDeadline = Duration.milliseconds(50)
    /// The most launch-bounded reads of the sealing item before the coordinator's custody check has given up: the
    /// window's surface, the surface's feed relay and the coordinator each read it once, each joining the outstanding
    /// call with a deadline of its own.
    static let launchReads = 4

    /// The app's launch reads of the sealing key are held past their deadline, so the account is observed blocked on
    /// custody; once the outstanding read answers, the app runs custody again and owns the account with nothing else
    /// waking it. A missing retry fails at rest, at once.
    @Test func lateSealingKeyAnswerRetriesCustodyAndOwnsTheAccount() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        scene.holdSealingReads(of: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        let time = scene.time
        for _ in 0..<Self.launchReads {
            await scene.settle { scene.milestones.index(of: "firstFrame") != nil || time.hasSleeper(ahead: Self.launchDeadline) }
            guard scene.milestones.index(of: "firstFrame") == nil else {
                break
            }
            await time.advance(by: Self.launchDeadline)
        }
        let coordinator = try #require(composition.process?.runtime.coordinator)
        for _ in 0..<Self.launchReads {
            await scene.settle(untilAsync: {
                await coordinator.state(of: account.key) == .observing(.blocked(.custody)) || time.hasSleeper(ahead: Self.launchDeadline)
            })
            guard await coordinator.state(of: account.key) != .observing(.blocked(.custody)) else {
                break
            }
            await time.advance(by: Self.launchDeadline)
        }
        let blocked = await coordinator.state(of: account.key)

        // Act
        scene.openSealingReads(of: account.key)
        await scene.settle(untilAsync: { Self.isOwning(await coordinator.state(of: account.key)) })
        let owned = await coordinator.state(of: account.key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(blocked == .observing(.blocked(.custody)))
        #expect(Self.isOwning(owned))
        #expect(end == .quit)
    }

    /// Whether `state` is owning.
    static func isOwning(_ state: OwnershipState?) -> Bool {
        guard case .owning = state else {
            return false
        }
        return true
    }
}
