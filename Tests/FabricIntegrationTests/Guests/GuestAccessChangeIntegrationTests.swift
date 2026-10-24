import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Re-composition when an owned account's access changes (PN 1.3.2, EI 1.36 step 6): the owner yields with its own
/// reason and the same process acquires again with the owner built for the new access.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestAccessChangeIntegrationTests {
    /// The in-place upgrade (`upgrade_emulation(old_token: .kept)`, weaker oracle, EI T7) turns the owned guest into a
    /// member: the production `ProcessRuntime` publishes `yielding(accessChanged)`, the reconciler's listing runs while
    /// the owner is yielding (the presenter holds it there until the test releases it, so the teardown is provably still
    /// running), and then `acquiring` and `owning` follow in the same process with an owner composed for `member`, never
    /// `yielding(requested)`. In a second run the app quits (`terminating`) while that teardown is held: the quit wins,
    /// no `acquiring` follows the yield, and the account is not owned when the runtime ends.
    @Test func accessChangeYieldsWithItsOwnReasonAndAcquiresAgain() async throws {
        // Arrange
        let variant = InstanceVariant(suite: "guests", guests: .allowedWithOperator)

        // Act
        let recomposed = try await GuestScenario.with(variant) { scenario in try await AccessChangeRun.upgrade(in: scenario, quitDuringTeardown: false) }
        let quit = try await GuestScenario.with(variant) { scenario in try await AccessChangeRun.upgrade(in: scenario, quitDuringTeardown: true) }

        // Assert
        #expect(recomposed.outcome == .upgraded)
        #expect(recomposed.heldWhile == .yielding(.accessChanged))
        #expect(AccessChangeRun.after(.yielding(.accessChanged), in: recomposed.states).contains(.acquiring), "\(recomposed.states)")
        #expect(AccessChangeRun.owningAfterYield(recomposed.states), "\(recomposed.states)")
        #expect(!recomposed.states.contains(.yielding(.requested)))
        #expect(recomposed.composed == .member)
        #expect(quit.outcome == .upgraded)
        #expect(quit.heldWhile == .yielding(.accessChanged))
        #expect(!AccessChangeRun.after(.yielding(.accessChanged), in: quit.states).contains(.acquiring), "\(quit.states)")
        #expect(!AccessChangeRun.owningAfterYield(quit.states), "\(quit.states)")
        #expect(quit.composed == nil)
    }
}

/// What one access-change run saw.
struct AccessChangeObservation: Sendable {
    /// The upgrade's outcome.
    let outcome: GuestUpgradeOutcome
    /// The guest's ownership state when the held listing was reached.
    let heldWhile: OwnershipState?
    /// Every ownership state the guest went through.
    let states: [OwnershipState]
    /// The profile of the owner at the end, `nil` when nothing owns the account.
    let composed: AccessProfile?
}

/// The steps of the access-change scenario.
enum AccessChangeRun {
    /// Signs a guest in, holds the presenter's next listing, upgrades the guest in place and, once the held listing is
    /// reached during the yield, either releases it and waits for the member owner, or quits the app first (`quit`
    /// returns once every slot is marked quitting, before the held teardown can end).
    static func upgrade(in scenario: GuestScenario, quitDuringTeardown: Bool) async throws -> AccessChangeObservation {
        let operator_ = try await scenario.instance.admin()
        let run = try await GuestRun.start(scenario)
        let token = scenario.instance.registrationToken
        try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: token)
        guard let presenter = scenario.environment.presenter as? RecordingPresenter else {
            throw AccessChangeError.presenter
        }
        let hold = await presenter.holdNextListing()
        let outcome = await run.upgrade.attempt(run.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: token))
        _ = try await eventuallyFinds("the owner yields with accessChanged", timeout: .seconds(30)) {
            run.changes.states(of: run.account).contains(.yielding(.accessChanged)) ? true : nil
        }
        try await withinDeadline("the yielding owner's listing is reached", timeout: .seconds(30)) { await hold.reached() }
        let heldWhile = run.changes.states(of: run.account).last
        let composed: AccessProfile?
        if quitDuringTeardown {
            await run.runtime.quit(.terminating)
            hold.release()
            await run.running.value
            composed = await run.runtime.coordinator.runtime(of: run.account)?.composedAccess
        } else {
            hold.release()
            let member = try await eventuallyFinds("the account is owned again by a member owner", timeout: .seconds(60)) {
                guard let owner = await run.runtime.coordinator.runtime(of: run.account), owner.composedAccess == .member else {
                    return nil as AccessProfile?
                }
                return owner.composedAccess
            }
            composed = member
            await run.stop()
        }
        return AccessChangeObservation(outcome: outcome, heldWhile: heldWhile, states: run.changes.states(of: run.account), composed: composed)
    }

    /// The states after the first `state`.
    static func after(_ state: OwnershipState, in states: [OwnershipState]) -> ArraySlice<OwnershipState> {
        guard let index = states.firstIndex(of: state) else {
            return []
        }
        return states[states.index(after: index)...]
    }

    /// Whether an `owning` follows the `accessChanged` yield.
    static func owningAfterYield(_ states: [OwnershipState]) -> Bool {
        after(.yielding(.accessChanged), in: states).contains { if case .owning = $0 { true } else { false } }
    }
}

/// Why the scenario could not run.
enum AccessChangeError: Error {
    /// The environment's presenter is not the recording double.
    case presenter
}
