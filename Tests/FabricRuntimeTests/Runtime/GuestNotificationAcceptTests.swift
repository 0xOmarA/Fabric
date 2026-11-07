import FabricAPI
import FabricCore
import FabricJSON
import FabricNotify
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// A guest's Accept from an invite notification that the server refuses because the room does not allow guests (PN
/// 1.3.7, ES 1.4.7, DC 9.10): the production runtime owns the guest against a `ServerModel` (`GuestWorld`), which, as a
/// server does, refuses a guest's join of a room without `can_join` guest access with 403 `M_FORBIDDEN`; the join is
/// submitted with the notification response's origin, as `NotificationResponseRouter` submits it. Every read follows a
/// settle, and no clock moves. How the alert's reason reads ("This room doesn't allow guests.") is
/// `NotificationRenderingTests`' subject, the reason a refused join gets from its code and the room
/// `GuestJoinFailureTests`'.
@Suite(.serialized, .scratchDirectory)
struct GuestNotificationAcceptTests {
    /// Bob invites the guest to a public room that writes no guest access. The guest's Accept from the invite
    /// notification sends one join, which the server refuses 403 and the engine does not retry; the guest stays invited,
    /// and the ledger presents one `responseNotSent` alert for the room whose reason is `guestsNotAllowed`.
    @Test func aRefusedNotificationAcceptOfARoomWithoutGuestAccessIsAlertedAsNotAllowingGuests() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"])
        let launch = try await world.launch()
        let bob = try world.model.registerUser("bob")
        let room = try await GuestNotificationAccept.publicRoom(by: bob, inviting: world.guest.userId, in: world)
        await world.settle()
        let identifier = try NotificationIdentifier("fab1.\(world.key.rawValue).e.7")
        let start = world.server.exchanges.count

        // Act
        try await GuestNotificationAccept.accept(room, answering: identifier, in: launch)
        let joins = world.guestRequests(from: start).filter { $0.method == .post && $0.path.hasSuffix("/join") }.count
        let invited = try await GuestNotificationAccept.isInvited(to: room, in: launch)
        let alerts = try await GuestNotificationAccept.responseAlerts(in: launch)
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(joins == 1)
        #expect(world.model.membership(of: world.guest.userId, in: room) == "invite")
        #expect(invited)
        #expect(alerts == [.guestsNotAllowed])
    }
}

/// The steps and reads of the notification Accept test.
enum GuestNotificationAccept {
    /// A room `creator` makes with the `public_chat` preset, which writes no `m.room.guest_access`, inviting `invitee`.
    static func publicRoom(by creator: ModelAccount, inviting invitee: UserId, in world: GuestWorld) async throws -> RoomId {
        let reply = await world.act(
            as: creator, .post, "/_matrix/client/v3/createRoom", body: ["preset": "public_chat", "invite": [.string(invitee.rawValue)]])
        guard case .answered(let answer) = reply, answer.status == 200, let room = try? JSONDocument.parse(answer.body).root.decode(String.self, at: "room_id")
        else {
            throw GuestWorldError.notOwned
        }
        return try RoomId(room)
    }

    /// Submits the join of `room` with the origin of a response to notification `identifier` and settles.
    static func accept(_ room: RoomId, answering identifier: NotificationIdentifier, in launch: GuestLaunch) async throws {
        let owner = try await launch.owner()
        let command = try Command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), origin: .notificationResponse(identifier))
        _ = try await owner.submitter.submit(command)
        _ = try await owner.owner.importer.importPending()
        await launch.world.settle()
    }

    /// Whether the guest's store holds it invited to `room`.
    static func isInvited(to room: RoomId, in launch: GuestLaunch) async throws -> Bool {
        let own = launch.world.guest.userId
        let membership = try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: own).ownMembership(of: room, in: snapshot)
        }.value
        if case .known(.invited) = membership {
            return true
        }
        return false
    }

    /// The reasons of every live `responseNotSent` notification the ledger presents.
    static func responseAlerts(in launch: GuestLaunch) async throws -> [NotSentReason] {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) -> [NotSentReason] in
            var reasons: [NotSentReason] = []
            for row in try LedgerInspection.presented(in: snapshot) where row.state == .pending || row.state == .delivered {
                if let request = try LedgerInspection.request(of: row, in: snapshot), case .responseNotSent(_, let reason) = request.text {
                    reasons.append(reason)
                }
            }
            return reasons
        }.value
    }
}
