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

    /// A guest reads a nio message in the shown room (held locally by the receipt gate, nothing sent), then its upgrade is answered for another device and
    /// the app is killed inside the new store's `sync.carryHeld` (`carryHeld.afterRead`, after the guest store's read and
    /// before the transaction that applies it): nothing was published. The next launch repeats the carry: the new store
    /// records the guest store in `carried_from` once, and the held position is published once, a read receipt at the
    /// message that tuwunel accepts.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: SalvageProfile.allCases)
    func aKillDuringCarryHeldRepeatsItWithoutASecondPublication(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let scenario = guests.scenario
            let nio = try await scenario.peer("roomowner")
            let app = try await scenario.launch(.app)
            let guest = try await guests.signInGuest(through: app)
            let room = try await guests.guestRoom(by: nio.account)
            try await guests.join(guest, to: [room], through: app, seenBy: nio.account)
            let message = try await guests.send("read me", to: room, as: nio.account)
            try await eventually("the guest's store places the message", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await app.eventStates([message], account: guest.key).first?.placements ?? 0 > 0
            }
            try await app.read(message, in: room, guest: guest)
            try await guests.emulate(.anotherDevice, oldToken: .kept)
            let mark = try await scenario.proxy.logMark()

            // Act
            try await guests.killUpgrade(guest, through: app, at: "carryHeld.afterRead")
            let receiptsBeforeRelaunch = try await Self.receipts(since: mark, in: scenario)
            guard let replacing = try guests.registry().first(where: { $0.replaces == guest.key && $0.stage == .active }) else {
                throw HarnessFailure.malformed(what: "the new device's row", reason: "not active after the kill")
            }
            let next = try await scenario.launch(.app)
            try await next.waitForOwning(replacing.account, timeout: .seconds(90))
            let carried = try await eventuallyFinds("the new store carries the guest's values", timeout: .seconds(120), interval: .milliseconds(200)) {
                let state = try await next.guestState(of: replacing.account)
                return state.carriedFrom.isEmpty || state.heldMarkers > 0 ? nil : state.carriedFrom
            }
            let receipts = try await eventuallyFinds("the held position is published", timeout: .seconds(90), interval: .milliseconds(200)) {
                let found = try await Self.receipts(since: mark, in: scenario)
                return found.contains { $0.status == 200 } ? found : nil
            }
            try await next.quit()

            // Assert
            #expect(receiptsBeforeRelaunch.isEmpty, "\(receiptsBeforeRelaunch.map(\.path))")
            #expect(carried == [guest.key.rawValue])
            #expect(receipts.compactMap { $0.path.removingPercentEncoding } == ["/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(message.rawValue)"])
            #expect(receipts.allSatisfy { $0.status == 200 })
        }
    }

    /// The read receipts any Fabric account sent since `mark`.
    private static func receipts(since mark: Int, in scenario: SystemScenario) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && $0.path.contains("/receipt/") }
    }
}
