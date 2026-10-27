import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest's upgrade (EI 1.36): the journal checks what the server did, and every attempt that changes nothing ends
/// typed with the guest as it was.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestUpgradeIntegrationTests {

    /// In place (the emulation turns the tuwunel guest into a full user with the same device, keeping its token, EI T8;
    /// weaker oracle, ES 4.2): the outcome is `upgraded`, the credentials and then the registry say member, the device and
    /// the `AccountKey` stay, the journal is gone after the member owner's first lease, the owner yielded with
    /// `accessChanged` and was acquired again in the same process (never `yielding(requested)`), and the member gate
    /// writes the marker once and records basis `serverMarker`.
    @Test func inPlaceUpgradeMakesTheGuestAMemberAndRecomposesItsOwner() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let operator_ = try await scenario.instance.admin()
            let run = try await GuestRun.start(scenario)
            try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)

            // Act
            let outcome = await run.upgrade.attempt(
                run.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: scenario.instance.registrationToken))
            let row = try await run.current()
            let store = try await eventuallyFinds("the member owner's gate is confirmed with the marker", timeout: .seconds(60)) {
                let state = try await run.store()
                return state.gateBasis == GateBasis.serverMarker.rawValue ? state : nil
            }
            let states = run.changes.states(of: run.account)
            let markerWrites = try await scenario.proxy.log().filter { $0.method == "PUT" && $0.path.contains("/account_data/") }
            await run.stop()

            // Assert
            #expect(outcome == .upgraded)
            #expect(row.access == .member)
            #expect(row.stage == .active)
            #expect(row.deviceId == run.row.deviceId)
            #expect(row.key == run.row.key)
            #expect(store.journal == .none)
            #expect(store.tokenAccess == TokenAccessCode.member)
            #expect(states.contains(.yielding(.accessChanged)))
            #expect(!states.contains(.yielding(.requested)))
            #expect(Self.owningAgainAfterAccessChange(states))
            #expect(markerWrites.count == 1)
        }
    }

    /// The `/register` requests logged since `mark`.
    private static func registers(since mark: Int, in scenario: GuestScenario) async throws -> Int {
        try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/register" }.count
    }

    /// Whether `outcome` is a failure.
    private static func isFailed(_ outcome: GuestUpgradeOutcome) -> Bool {
        if case .failed = outcome {
            return true
        }
        return false
    }

    /// Whether `states` show an `owning` after the `accessChanged` yield.
    private static func owningAgainAfterAccessChange(_ states: [OwnershipState]) -> Bool {
        guard let yield = states.firstIndex(of: .yielding(.accessChanged)) else {
            return false
        }
        return states[yield...].contains { if case .owning = $0 { true } else { false } }
    }
}
