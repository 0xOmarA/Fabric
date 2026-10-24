import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest token rejected while an upgrade's exchange is in flight (EI 1.10 step 5, EI 1.36; PLAN W12.4): while the
/// store holds a `guest_upgrade` row, a definitive rejection makes the guest `softLoggedOut(.upgradeInterrupted)`, never
/// `retired`, since the server may have replaced the token with the upgraded account's; the end of the attempt decides.
/// An app host runs the production upgrade through its `upgradeGuest` line while the proxy holds the `/register`
/// answer back. Each case runs plain and under the `spec-minimum` and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestTokenRejectionSystemTests {
    /// Under `.revokedBeforeAnswer` the guest's own long poll meets 401 while the `/register` answer is held, and the
    /// account becomes `softLoggedOut(.upgradeInterrupted)`, not `retired`; once the answer is released it commits, the
    /// outcome is `upgraded` and the stage `active` with member access, and it stays so once every request the revoked
    /// guest token had in flight was answered (its 401 is the old token's, never the member's). A 401 the proxy forces once on a valid guest
    /// token (a soft logout, which needs no `whoami` to be definitive, EI 1.10 step 5), followed by
    /// `.refused(M_FORBIDDEN)`, interrupts the guest the same way, ends `notOffered`, and `whoami` returns the stage to
    /// `active`. A guest token the proxy rejects for good, followed by the same refusal, stays
    /// `softLoggedOut(.upgradeInterrupted)` while the attempt runs and is `retired(.deviceRevoked)` only after it ended.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)), arguments: SalvageProfile.allCases)
    func aRejectedGuestTokenDuringTheUpgradeExchangeDoesNotRetireTheAccount(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let app = try await guests.scenario.launch(.app)
            let revokedFirst = try await guests.signInGuest(through: app, name: "Ada")
            let rejectedOnce = try await guests.signInGuest(through: app, name: "Bea")
            let rejectedForGood = try await guests.signInGuest(through: app, name: "Cy")
            let owner = try await guests.scenario.instance.registerUser(prefix: "wakeowner")
            var rooms: [AccountKey: RoomId] = [:]
            for guest in [revokedFirst, rejectedOnce, rejectedForGood] {
                let room = try await guests.guestRoom(by: owner)
                try await guests.join(guest, to: [room], through: app, seenBy: owner)
                rooms[guest.key] = room
            }
            let wake: @Sendable (SystemGuest) async throws -> Void = { [rooms] guest in
                guard let room = rooms[guest.key] else {
                    return
                }
                _ = try await guests.send("wake", to: room, as: owner)
            }

            // Act
            try await guests.emulate(.inPlace, oldToken: .revokedBeforeAnswer)
            let revoked = try await HeldExchange.run(revokedFirst, through: app, in: guests, stageAnswers: 2, wake: wake) { _ in }
            let revokedToken = revokedFirst.user.accessToken
            try await eventually("every request of the revoked guest token is answered", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await guests.scenario.proxy.log().filter { $0.accessToken == revokedToken }.allSatisfy { $0.progress == .finished }
            }
            let revokedSettled = try guests.row(of: revokedFirst.key)
            try await guests.emulate(.refused("M_FORBIDDEN"), oldToken: .kept)
            let once = try await HeldExchange.run(rejectedOnce, through: app, in: guests, stageAnswers: 1, wake: wake) { guest in
                try await guests.scenario.proxy.addRule(
                    ProxyMatch(path: "/sync$", token: guest.user.accessToken), .replace(HeldExchange.softLogout, forward: .never), times: 1)
            }
            let activeAgain = try await guests.waitForStage(.active, of: rejectedOnce.key)
            let forGood = try await HeldExchange.run(rejectedForGood, through: app, in: guests, stageAnswers: 1, wake: wake) { guest in
                try await guests.scenario.proxy.addRule(ProxyMatch(token: guest.user.accessToken), .replace(HeldExchange.unknownToken, forward: .never))
            }
            let retired: GuestRegistryRow
            do {
                retired = try await guests.waitForStage(.revokedHardLogout, of: rejectedForGood.key)
            } catch {
                throw try await GuestDiagnosis.failure("the rejected guest's retirement", guest: rejectedForGood, in: guests, cause: error)
            }

            // Assert
            #expect(revoked.whileHeld == [.upgradeInterrupted])
            #expect(revoked.outcome == "upgraded")
            #expect(revoked.after?.stage == .active)
            #expect(revoked.after?.access == GuestRegistryRow.member)
            #expect(revoked.after?.device == revokedFirst.user.deviceID)
            #expect(revokedSettled?.stage == .active, "the revoked guest token's last answers ended the upgraded session: \(String(describing: revokedSettled))")
            #expect(revokedSettled?.access == GuestRegistryRow.member)
            #expect(once.whileHeld == [.upgradeInterrupted])
            #expect(once.outcome == "notOffered")
            #expect(activeAgain.access == GuestRegistryRow.guest)
            #expect(forGood.whileHeld == [.upgradeInterrupted])
            #expect(forGood.outcome == "notOffered")
            #expect(forGood.after?.stage == .revokedHardLogout)
            #expect(retired.access == GuestRegistryRow.guest)
        }
    }
}

/// One upgrade attempt whose `/register` answers the proxy holds: with two requests (a UIA challenge, then the stage
/// answer) the challenge is held until the answer's own hold is armed, so the rules apply to the right requests; the
/// answer stays held while `whileHolding` runs and `wake` ends the guest's long poll at once (a message in its room), so
/// the guest's next `/sync` meets the rejection well before the held request's own deadline, and the guest's stage is
/// read until it settles; then the answer is released and the attempt ends.
struct HeldExchange: Sendable {
    /// The stages the guest showed while the answer was held, once settled (distinct, in order).
    let whileHeld: [RegistryStage]
    /// The attempt's outcome.
    let outcome: String
    /// The guest's row right after the attempt ended.
    let after: GuestRegistryRow?

    /// 401 `M_UNKNOWN_TOKEN` with `soft_logout: true`: a definitive answer without a `whoami` confirmation (EI 1.10 step 5).
    static let softLogout = ReplacementResponse(
        status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "rejected once by the test", "soft_logout": true]))

    /// 401 `M_UNKNOWN_TOKEN`, not soft: definitive once `whoami` confirms it.
    static let unknownToken = ReplacementResponse(
        status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "rejected by the test", "soft_logout": false]))

    /// Runs the attempt of `guest` through `app`, holding the `stageAnswers`th `/register` answer while `whileHolding`
    /// runs and the guest becomes `softLoggedOut(.upgradeInterrupted)`.
    static func run(
        _ guest: SystemGuest, through app: SystemHost, in guests: GuestSystem, stageAnswers: Int,
        wake: @Sendable (SystemGuest) async throws -> Void, whileHolding: @Sendable (SystemGuest) async throws -> Void
    ) async throws -> HeldExchange {
        let proxy = guests.scenario.proxy
        let register = ProxyMatch.exactPath("/_matrix/client/v3/register", method: .post)
        if stageAnswers > 1 {
            try await proxy.addRule(register, .hold(name: "upgrade-challenge", until: .release), times: 1)
        } else {
            try await proxy.addRule(register, .hold(name: "upgrade-answer", until: .release), times: 1)
        }
        let attempt = Task { try await guests.upgrade(guest, through: app) }
        if stageAnswers > 1 {
            try await eventually("the proxy holds the upgrade's challenge", timeout: .seconds(60), interval: .milliseconds(50)) {
                try await proxy.pending().holds.contains("upgrade-challenge")
            }
            try await proxy.addRule(register, .hold(name: "upgrade-answer", until: .release), times: 1)
            try await proxy.release(name: "upgrade-challenge")
        }
        try await eventually("the proxy holds the upgrade's answer", timeout: .seconds(60), interval: .milliseconds(50)) {
            try await proxy.pending().holds.contains("upgrade-answer")
        }
        try await whileHolding(guest)
        try await wake(guest)
        let interrupted: GuestRegistryRow
        do {
            interrupted = try await guests.waitForStage(.upgradeInterrupted, of: guest.key, timeout: .seconds(120))
        } catch {
            throw try await GuestDiagnosis.failure("the guest's interruption", guest: guest, in: guests, cause: error)
        }
        let settled = try guests.row(of: guest.key)
        try await proxy.release(name: "upgrade-answer")
        let outcome = try await attempt.value
        let after = try guests.row(of: guest.key)
        let stages = [interrupted.stage, settled?.stage].compactMap { $0 }
        return HeldExchange(
            whileHeld: stages.reduce(into: []) { if $0.last != $1 { $0.append($1) } }, outcome: outcome, after: after)
    }
}
