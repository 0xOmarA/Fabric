import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest's upgrade answered for another device (EI 1.36 step 3, EI 1.9, DC 9.10; PLAN W12.4) across processes: the new
/// device's creation as `replacingGuest`, finished by the next launch's `CreationRecovery` whether or not the guest is ever
/// acquired again, and `sync.carryHeld` repeated after a kill. tuwunel cannot upgrade a guest (EI T7), so the proxy's
/// upgrade emulation performs it (weaker oracle, ES 4.2). Each case runs plain and under the `spec-minimum` and `hostile`
/// proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeElsewhereSystemTests {
    /// On the other-device path the app is killed at `creation.afterCreationTransaction`; then, while no host runs, the
    /// guest's account directory is moved aside and an agent started alone, whose custody check retires the guest
    /// `storeMissing` and which never resolves creations. The next app launch's recovery finishes the new row: it is
    /// `active`, the guest is still `retired(.storeMissing)`, no row is `creating`, and the guest was never acquired again.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: SalvageProfile.allCases)
    func aNewDeviceReplacingARetiredGuestIsFinishedAtTheNextLaunch(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let scenario = guests.scenario
            let app = try await scenario.launch(.app)
            let guest = try await guests.signInGuest(through: app)
            try await guests.emulate(.anotherDevice, oldToken: .kept)
            try await guests.killUpgrade(guest, through: app, at: "creation.afterCreationTransaction")
            guard let replacing = try guests.registry().first(where: { $0.replaces == guest.key }) else {
                throw HarnessFailure.malformed(what: "the new device's row", reason: "none after the kill")
            }
            let aside = scenario.folder.appending(path: "aside-\(guest.key.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: guests.directory(of: guest.key), to: aside)
            let agent = try await scenario.launch(.agent)
            let retired = try await guests.waitForStage(.storeMissing, of: guest.key)
            let replacingWhileAgentRan = try guests.row(of: replacing.account)?.stage
            try await agent.quit()

            // Act
            let next = try await scenario.launch(.app)
            let resolutions = try await next.creationRecovery(timeout: .seconds(90))
            try await next.waitForOwning(replacing.account, timeout: .seconds(90))
            let rows = try guests.registry()
            let guestOwnership = next.ownership(of: guest.key)
            try await next.quit()

            // Assert
            #expect(retired.stage == .storeMissing)
            #expect(replacingWhileAgentRan.map(RegistryStage.isCreating) == true)
            #expect(resolutions == [RecoveredCreation(account: replacing.account, outcome: "finished")])
            #expect(rows.first { $0.account == replacing.account }?.stage == .active)
            #expect(rows.first { $0.account == guest.key }?.stage == .storeMissing)
            #expect(rows.allSatisfy { !RegistryStage.isCreating($0.stage) })
            #expect(!guestOwnership.contains { $0.state == "owning" })
        }
    }

    /// The read receipts any Fabric account sent since `mark`.
    private static func receipts(since mark: Int, in scenario: SystemScenario) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && $0.path.contains("/receipt/") }
    }
}
