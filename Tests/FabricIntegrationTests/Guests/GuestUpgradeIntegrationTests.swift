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
    /// Plain tuwunel, strong oracle (EI T7): the upgrade's `/register` with `guest_access_token` is answered
    /// `M_USER_IN_USE` before any stage, which gives `notOffered`; the registry, the credentials and the store are
    /// unchanged (no journal row), the guest keeps syncing, and no other account appears.
    @Test func upgradeOnTuwunelIsNotOfferedAndChangesNothing() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let run = try await GuestRun.start(scenario)
            let mark = try await scenario.proxy.logMark()

            // Act
            let outcome = await run.upgrade.attempt(
                run.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: scenario.instance.registrationToken))
            let registrations = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/register" }
            let row = try await run.current()
            let store = try await run.store()
            let rows = try await scenario.registry.accounts()
            try await run.waitForSync(after: try await scenario.proxy.logMark())
            await run.stop()

            // Assert
            #expect(outcome == .notOffered)
            #expect(registrations.map(\.status) == [400])
            #expect(row.access == .guest)
            #expect(row.stage == .active)
            #expect(store == GuestStoreState(journal: .none, tokenAccess: TokenAccessCode.guest, gateBasis: GateBasis.localEvidence.rawValue))
            #expect(rows.map(\.key) == [run.account])
        }
    }

    /// Attempts that change nothing end typed, each with the journal row gone, the registry and credentials still a
    /// guest's and the guest syncing: a `whoami` whose `is_guest` the proxy deletes gives `notOffered` with no
    /// `/register`; the emulation's `stillGuest` answer gives `notUpgraded`; `refused(M_GUEST_ACCESS_FORBIDDEN)` and
    /// `refused(M_FORBIDDEN)` give `notOffered` before any stage; `/login` offering `m.login.sso` with
    /// `oauth_aware_preferred` gives `notOffered` with no `/register`; and cancelling at the UIA stage gives `failed`.
    @Test func upgradeOutcomesThatChangeNothingEndTyped() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let operator_ = try await scenario.instance.admin()
            let run = try await GuestRun.start(scenario)
            let token = scenario.instance.registrationToken
            let responder = UpgradeResponder(token: token)
            let password = Passphrase("chosen-pw")

            // Act
            let whoamiRule = try await scenario.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/account/whoami$"), .rewrite([.delete(path: "is_guest")]))
            let noGuestMark = try await scenario.proxy.logMark()
            let withoutGuestFlag = await run.upgrade.attempt(run.account, password: password, responder: responder)
            let noGuestRegisters = try await Self.registers(since: noGuestMark, in: scenario)
            try await scenario.proxy.removeRule(whoamiRule)
            try await scenario.proxy.emulateGuestUpgrade(.stillGuest, oldToken: .kept, operator: operator_, registrationToken: token)
            let stillGuest = await run.upgrade.attempt(run.account, password: password, responder: responder)
            try await scenario.proxy.emulateGuestUpgrade(
                .refused("M_GUEST_ACCESS_FORBIDDEN"), oldToken: .kept, operator: operator_, registrationToken: token)
            let refusedGuestAccess = await run.upgrade.attempt(run.account, password: password, responder: responder)
            try await scenario.proxy.emulateGuestUpgrade(.refused("M_FORBIDDEN"), oldToken: .kept, operator: operator_, registrationToken: token)
            let refusedForbidden = await run.upgrade.attempt(run.account, password: password, responder: responder)
            try await scenario.proxy.stopEmulatingGuestUpgrade()
            let loginRule = try await scenario.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/login$"),
                .replace(
                    ReplacementResponse(
                        status: 200, body: .json(["flows": [["type": "m.login.sso", "oauth_aware_preferred": true]]])),
                    forward: .never))
            let oauthMark = try await scenario.proxy.logMark()
            let prefersOAuth = await run.upgrade.attempt(run.account, password: password, responder: responder)
            let oauthRegisters = try await Self.registers(since: oauthMark, in: scenario)
            try await scenario.proxy.removeRule(loginRule)
            try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: token)
            let cancelled = await run.upgrade.attempt(run.account, password: password, responder: UpgradeResponder(token: nil))
            try await scenario.proxy.stopEmulatingGuestUpgrade()
            let row = try await run.current()
            let store = try await run.store()
            try await run.waitForSync(after: try await scenario.proxy.logMark())
            await run.stop()

            // Assert
            #expect(withoutGuestFlag == .notOffered)
            #expect(noGuestRegisters == 0)
            #expect(stillGuest == .notUpgraded)
            #expect(refusedGuestAccess == .notOffered)
            #expect(refusedForbidden == .notOffered)
            #expect(prefersOAuth == .notOffered)
            #expect(oauthRegisters == 0)
            #expect(Self.isFailed(cancelled), "\(cancelled)")
            #expect(row.access == .guest)
            #expect(row.stage == .active)
            #expect(store.journal == .none)
            #expect(store.tokenAccess == TokenAccessCode.guest)
        }
    }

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
