import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// Re-composition when an owned account's access changes (PN 1.3.2, EI 1.36 step 6): the owner yields with its own
/// reason and the same process acquires again with the owner built for the new access. A guest owned by the production
/// app runtime (`GuestWorld`) is upgraded in place with its token kept (the model's emulation of tuwunel when an
/// operator gives a guest a password, EI T7). The unit's presenter holds its next listing of delivered notifications,
/// which the yielding owner's last reconciliation pass reads, so the teardown is provably still running when the test
/// looks. Every wait is on the runtime's own events; no clock moves.
@Suite(.scratchDirectory)
struct GuestAccessChangeTests {
    /// The upgrade ends `upgraded`; the held listing is reached while the guest's owner is `yielding(accessChanged)`;
    /// once it is let go, `acquiring` and `owning` follow in the same process with an owner composed for `member`, and the
    /// owner never yielded as `requested`.
    @Test func anAccessChangeYieldsWithItsOwnReasonAndTheSameProcessAcquiresAMemberOwner() async throws {
        // Arrange
        let change = try await AccessChange.start()

        // Act
        let heldWhile = await change.untilTheTeardownListingIsHeld()
        change.world.unit.presenter.listings.open()
        let outcome = await change.upgrading.value
        let states = await change.launch.recorder.waitForOwning(times: change.ownedBefore + 1)
        await change.world.time.settle()
        let composed = await change.launch.runtime.coordinator.runtime(of: change.world.key)?.composedAccess
        await change.launch.quit()
        change.world.server.shutDown()
        let after = AccessChange.after(.yielding(.accessChanged), in: states)

        // Assert
        #expect(outcome == .upgraded)
        #expect(heldWhile == .yielding(.accessChanged))
        #expect(after.contains(.acquiring), "\(states)")
        #expect(after.contains { $0.isOwning }, "\(states)")
        #expect(!states.contains(.yielding(.requested)))
        #expect(composed == .member)
    }

    /// The app quits (`terminating`) while the access change's teardown is held: the quit wins, no `acquiring` follows
    /// the yield, nothing is owning after it, and the account is not owned when the runtime's run ends.
    @Test func aQuitWhileTheAccessChangeTeardownIsHeldLeavesTheAccountUnowned() async throws {
        // Arrange
        let change = try await AccessChange.start()
        let heldWhile = await change.untilTheTeardownListingIsHeld()

        // Act
        await change.launch.runtime.quit(.terminating)
        change.world.unit.presenter.listings.open()
        await change.launch.running.value
        let outcome = await change.upgrading.value
        let composed = await change.launch.runtime.coordinator.runtime(of: change.world.key)?.composedAccess
        let states = change.launch.recorder.history
        change.world.server.shutDown()
        let after = AccessChange.after(.yielding(.accessChanged), in: states)

        // Assert
        #expect(outcome == .upgraded)
        #expect(heldWhile == .yielding(.accessChanged))
        #expect(!after.contains(.acquiring), "\(states)")
        #expect(!after.contains { $0.isOwning }, "\(states)")
        #expect(composed == nil)
    }
}

/// An in-place upgrade of an owned guest, running as a tracked task, with the presenter's next listing held.
struct AccessChange: Sendable {
    /// The world.
    let world: GuestWorld
    /// The guest's runtime.
    let launch: GuestLaunch
    /// The listings read before the hold.
    let readsBefore: Int
    /// How many times the guest was owned before the upgrade.
    let ownedBefore: Int
    /// The upgrade attempt.
    let upgrading: Task<GuestUpgradeOutcome, Never>

    /// A guest owned by the app's runtime on a server that upgrades it in place keeping its token, the presenter holding
    /// every listing after those read so far, and the upgrade attempt started with the model's registration token.
    static func start() async throws -> AccessChange {
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let launch = try await world.launch()
        let readsBefore = world.unit.presenter.listings.count
        world.unit.presenter.listings.hold(after: readsBefore)
        let ownedBefore = launch.recorder.history.filter(\.isOwning).count
        let upgrade = launch.runtime.guestUpgrade(authenticator: NoBrowserAvailable())
        let key = world.key
        let upgrading = world.time.activity.root("test.upgrade") {
            await upgrade.attempt(key, password: Passphrase("chosen-pw"), responder: ScriptedStageAnswer(answer: .registrationToken("model-registration-token")))
        }
        return AccessChange(world: world, launch: launch, readsBefore: readsBefore, ownedBefore: ownedBefore, upgrading: upgrading)
    }

    /// The guest's ownership state once the first held listing started.
    func untilTheTeardownListingIsHeld() async -> OwnershipState? {
        await world.unit.presenter.listings.waitForReads(readsBefore + 1)
        return launch.recorder.history.last
    }

    /// The states after the first `state`.
    static func after(_ state: OwnershipState, in states: [OwnershipState]) -> ArraySlice<OwnershipState> {
        guard let index = states.firstIndex(of: state) else {
            return []
        }
        return states[states.index(after: index)...]
    }
}
