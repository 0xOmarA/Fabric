import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Removing a guest across processes (EI 1.11, 1.36; ES 1.4.7; PLAN W12.4): through `GuestRemoval`, the production entry
/// the Accounts pane's model calls, reached by an app host's `removeAccount` line, while an upgrade is unresolved, after
/// one completed on another device, and with the app killed between the wipe and the leaves. tuwunel with the proxy's
/// `guest_strict` rule and upgrade emulation, and a nio peer whose user owns the rooms and reads the guest's membership.
/// Each case runs plain and under the `spec-minimum` and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestRemovalSystemTests {

    /// With "Leave conversations" on, a guest's removal killed after the wipe (`logout.afterSealingKeyDeleted`, before its
    /// server step) has sent no leave; the next launch of `role` alone resumes the journal: the proxy log holds one leave
    /// per room the store held (two joined, one invite declined) and no `/logout`, the room owner reads the guest's
    /// membership as `leave` in each, and the registry row goes.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: [HostRoleArgument.app, .agent], SalvageProfile.allCases)
    func aKillBetweenTheWipeAndTheLeavesResumesThemAtTheNextLaunchOfEitherRole(_ role: HostRoleArgument, _ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let nio = try await guests.scenario.peer("roomowner")
            let app = try await guests.scenario.launch(.app)
            let guest = try await guests.signInGuest(through: app)
            let joined = [try await guests.guestRoom(by: nio.account), try await guests.guestRoom(by: nio.account)]
            try await guests.join(guest, to: joined, through: app, seenBy: nio.account)
            let invited = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld(joined + [invited], of: guest, through: app)
            let mark = try await guests.scenario.proxy.logMark()

            // Act
            try await app.arm("logout.afterSealingKeyDeleted")
            let removal = Task { try await app.removeAccount(guest.key, leaveConversations: true) }
            let killed = try await app.waitForCrashPoint(timeout: .seconds(120))
            _ = await removal.result
            let leavesBeforeResume = try await guests.requests(of: guest, endingWith: "/leave", since: mark).count
            let wiped = !FileManager.default.fileExists(atPath: guests.directory(of: guest.key).path(percentEncoded: false))
            let resumed = try await guests.scenario.launch(role)
            try await eventually("the removed guest's row goes", timeout: .seconds(120), interval: .milliseconds(200)) {
                try guests.row(of: guest.key) == nil
            }
            let leaves = try await guests.requests(of: guest, endingWith: "/leave", since: mark)
            let logouts = try await guests.logouts(since: mark)
            var memberships: [String] = []
            for room in joined + [invited] {
                memberships.append(try await guests.membership(of: guest.user.userID, in: room, as: nio.account))
            }
            try await resumed.quit()

            // Assert
            #expect(killed)
            #expect(leavesBeforeResume == 0)
            #expect(wiped)
            #expect(Set(leaves.compactMap { $0.path.removingPercentEncoding }) == Set((joined + [invited]).map { "/_matrix/client/v3/rooms/\($0.rawValue)/leave" }))
            #expect(leaves.count == 3)
            #expect(logouts.isEmpty)
            #expect(memberships == ["leave", "leave", "leave"])
        }
    }
}
