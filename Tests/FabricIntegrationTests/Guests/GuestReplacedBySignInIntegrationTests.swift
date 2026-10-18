import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A member sign-in of an unfinished guest's user (EI 1.9, 1.36): the new session replaces the guest in one step.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestReplacedBySignInIntegrationTests {
    /// Under `upgrade_emulation(old_token: .revokedAtAnswer)` with the `/register` answer dropped, after the guest read a
    /// room, the guest becomes `softLoggedOut(.upgradeInterrupted)` with its `requested` row; a password sign-in as the
    /// guest's user through the production sign-in sheet creates a row whose `replaces` names the guest and which is
    /// `active` while the guest is `retired(.replacedAtUpgrade)`, so the registry never ends with two ownable rows of the
    /// user, and `carryHeld` publishes the guest's held read position once (weaker oracle, EI T7).
    @Test func signingInAsAnUnfinishedGuestsUserReplacesTheGuest() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let run = try await GuestRun.start(scenario)
            let room = try await GuestRooms.joinOne(run, member: member)
            let newest = try await GuestRooms.send("read me", in: room, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([newest], of: run)
            try await GuestPositions.markRead(newest, in: room, run: run)
            _ = try await GuestPositions.waitForOutbox(count: 1, of: run)
            try await scenario.proxy.emulateGuestUpgrade(
                .inPlace, oldToken: .revokedAtAnswer, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let responder = DroppingAnswerResponder(proxy: scenario.proxy, token: scenario.instance.registrationToken)
            _ = await run.upgrade.attempt(run.account, password: Passphrase("chosen-pw"), responder: responder)
            let interrupted = try await eventuallyFinds("the guest is soft logged out by the interrupted upgrade", timeout: .seconds(90)) {
                let row = try await run.current()
                return row.stage == .softLoggedOut(.upgradeInterrupted) ? row : nil
            }
            let journal = try await run.store().journal
            let mark = try await scenario.proxy.logMark()

            // Act
            let signedIn = try await scenario.signIn(user: run.row.userId.rawValue, password: "chosen-pw")
            let receipts = try await GuestPositions.waitForReceipts(count: 1, since: mark, in: scenario)
            let rows = try await scenario.registry.accounts()
            await run.stop()

            // Assert
            #expect(interrupted.access == .guest)
            #expect(journal != .none)
            guard case .signedIn(let created) = signedIn else {
                Issue.record("not signed in: \(signedIn)")
                return
            }
            let replacing = rows.first { $0.key == created }
            #expect(replacing?.replaces == .replacing(run.account))
            #expect(replacing?.stage == .active)
            #expect(rows.first { $0.key == run.account }?.stage == .retired(.replacedAtUpgrade))
            #expect(rows.filter { $0.userId == run.row.userId && Self.isOwnable($0) }.count == 1)
            #expect(receipts.compactMap { $0.path.removingPercentEncoding } == ["/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(newest.rawValue)"])
        }
    }

    /// Whether `row` can be owned.
    private static func isOwnable(_ row: RegisteredAccount) -> Bool {
        switch row.stage {
        case .active, .softLoggedOut: true
        case .creating, .loggingOut, .retired, .unknown: false
        }
    }
}

/// Answers the registration-token stage after making the proxy drop the answer of the request that carries it, so the
/// server performs the upgrade and the client never learns it.
struct DroppingAnswerResponder: UIAResponder {
    /// The proxy.
    let proxy: FaultProxy
    /// The registration token.
    let token: String

    /// Arms the drop, then answers.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        _ = try? await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .dropAfterForward, times: 1)
        return .registrationToken(token)
    }
}
