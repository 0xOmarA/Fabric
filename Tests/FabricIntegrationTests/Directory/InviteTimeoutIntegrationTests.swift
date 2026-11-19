import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Add People against tuwunel through the app's production composition when the server's answer to an invitation is
/// late: the form stops waiting at its limit, says the invitation may still arrive, and Try Again sends nothing more,
/// so the server is sent one invitation. Bob invites Carol with the backend `AccountSurface.admin.inviter` hands the form;
/// the proxy holds the invitation on its virtual clock before the server sees it, then lets it go; Carol, the second
/// person, finds the invitation in her own sync, and the proxy's log is what the server was sent. The invitation is held
/// before the server, not its answer: the form ends an invitation once Bob's store shows it (`MemberInvited`), so a
/// server that had applied it could show it through Bob's sync before the limit, whatever the load.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InviteTimeoutIntegrationTests {
    /// How long the proxy holds the invitation on its clock: past the form's limit, which runs on the app's clock.
    static let late = InviteModel.limit * 4

    @Test func aLateInvitationIsSentOnceAndArrives() async throws {
        try await AppSurfaceScenario.with(user: "bob") { scenario in
            // Arrange
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Late"], in: scenario)
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/rooms/[^/]+/invite$"), .delay(Self.late, at: .request), times: 1)
            let clock = ManualTimeSource()
            let model = InviteModel(room: room, inviter: scenario.surface.admin.inviter, people: ScriptedNoPeople(), time: clock.timeSource)
            let mark = try await scenario.proxy.logMark()

            // Act
            model.invite(carol.userID.rawValue)
            var change = try await scenario.proxy.pendingMarked().mark
            while try await !scenario.proxy.log(since: mark).contains(where: { $0.method == "POST" && $0.path.hasSuffix("/invite") }) {
                change = try await scenario.proxy.awaitChange(since: change)
            }
            await clock.advance(by: InviteModel.limit)
            await model.settled()
            let timedOut = model.state
            model.retryFailed()
            let afterRetry = model.state
            try await scenario.proxy.advanceClock(by: Self.late)
            let facts = RoomFacts(account: scenario.user.userID)
            let invitee = carol.userID
            try await UpgradeSteps.untilStored(scenario, "Carol invited") { snapshot throws(StoreFailure) in
                guard case .content(let content) = try facts.state("m.room.member", stateKey: invitee.rawValue, of: room, in: snapshot),
                    (try? content.decode(String.self, at: "membership")) == "invite"
                else {
                    return nil
                }
                return true
            }
            let invites = try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && $0.path.hasSuffix("/invite") }.count
            let carolsSync = try await scenario.server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync"), as: carol)
                .requiring(status: 200..<300, path: "sync").document().root
            let invitedToRoom = (try? carolsSync.member("rooms").member("invite").member(JSONKey(room.rawValue))) != nil

            // Assert
            #expect(timedOut == .finished([InviteResult(user: invitee, outcome: nil)]))
            #expect(afterRetry == timedOut)
            #expect(invites == 1)
            #expect(invitedToRoom)
        }
    }
}

/// A people search that finds nobody: the test types a user ID.
nonisolated private struct ScriptedNoPeople: PeopleFinding {
    /// Nobody.
    func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult {
        PeopleSearchResult(people: [], serverFailure: nil)
    }
}
