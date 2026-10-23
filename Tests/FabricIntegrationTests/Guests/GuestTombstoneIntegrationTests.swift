import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A guest follows a tombstone (DC 9.8, 9.10): it joins the successor by room ID, and the chat stays direct through the
/// held row the migration copies, with no shared-document write.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestTombstoneIntegrationTests {
    /// Behind `guest_strict` and `upgrade_emulation(old_token: .kept)`: the other user starts a direct chat with the guest
    /// (`is_direct`, invite-only, guest access `can_join`), which the guest accepts through its production join, then
    /// upgrades the room (tuwunel copies the guest access and the join rule and invites no one, EI T6) and invites the
    /// guest to the successor through `/invite`, whose member event for the guest does not carry `is_direct: true`
    /// (tuwunel passes `false`), so only the migration can mark the chat direct. The guest's "Join the new room" (the two
    /// production commands of `SuccessorJoinCommands`) joins the successor through `POST /rooms/{roomId}/join`, never
    /// `/join/{roomIdOrAlias}` and with no `server_name`; its log holds no shared-document write, `guest_strict` refuses
    /// nothing, and the successor is held direct under the same inviter as the predecessor (the migration copied the
    /// `direct_held` row). After the upgrade the account's `m.direct` on the server lists both rooms under the other
    /// user.
    @Test func guestFollowsATombstoneAndKeepsTheChatDirect() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let run = try await GuestRun.start(scenario)
            let old = try await GuestTombstones.directChat(as: member, with: run.row.userId, in: scenario)
            try await GuestRooms.waitForRooms([old], of: run)
            try await GuestRooms.join(old, run: run)
            _ = try await GuestTombstones.waitForHeld(old, of: run)
            let new = try await GuestTombstones.upgrade(old, as: member, in: scenario)
            try await GuestTombstones.invite(run.row.userId, to: new, as: member, in: scenario)
            let invitedDirect = try await GuestTombstones.isDirect(member: run.row.userId, in: new, as: member, scenario: scenario)
            try await GuestRooms.waitForRooms([new], of: run)
            let mark = try await scenario.proxy.logMark()
            let commands = SuccessorJoinCommands(predecessor: old, successor: new, tombstoneSender: member.userID)
            let owner = try await scenario.owner(of: run.account, in: run.runtime)

            // Act
            _ = try await owner.submitter.submit(try Command(commands.join, lane: .serial(.room(new)), origin: .ui))
            _ = try await owner.submitter.submit(try Command(commands.migration, lane: .independent, origin: .ui))
            let held = try await GuestTombstones.waitForHeld(new, of: run)
            let heldOld = try await GuestTombstones.waitForHeld(old, of: run)
            let joinLog = try await scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            let forbidden = try await scenario.proxy.guestState().forbidden
            try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let outcome = await run.upgrade.attempt(
                run.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: scenario.instance.registrationToken))
            let direct = try await GuestTombstones.waitForDirect([old, new], under: member.userID, run: run)
            await run.stop()

            // Assert
            #expect(!invitedDirect)
            #expect(held == member.userID.rawValue)
            #expect(heldOld == member.userID.rawValue)
            let joins = joinLog.filter { $0.method == "POST" && $0.path.contains("/join") }
            #expect(joins.map { $0.path.removingPercentEncoding ?? $0.path } == ["/_matrix/client/v3/rooms/\(new.rawValue)/join"])
            #expect(joins.allSatisfy { $0.query["server_name"] == nil && $0.query["via"] == nil })
            #expect(joinLog.filter { $0.path.contains("/account_data/") || $0.path.contains("/tags/") || $0.path.contains("/pushrules/") }.isEmpty)
            #expect(forbidden == 0)
            #expect(outcome == .upgraded)
            #expect(Set(direct) == Set([old.rawValue, new.rawValue]))
        }
    }
}

/// The steps of the tombstone scenario.
enum GuestTombstones {
    /// A direct chat `member` starts with `guest`: invite-only, guest access `can_join`.
    static func directChat(as member: TestAccount, with guest: UserId, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = [
            "preset": "private_chat", "is_direct": true, "invite": [.string(guest.rawValue)],
            "initial_state": [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Upgrades `room` to version 11 as `member`; the successor.
    static func upgrade(_ room: RoomId, as member: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let text = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/upgrade", body: ["new_version": "11"]),
            as: member
        ).requiring(status: 200..<300, path: "upgrade").document().root.decode(String.self, at: "replacement_room")
        return try RoomId(text)
    }

    /// Invites `user` to `room` through `/invite` as `member`.
    static func invite(_ user: UserId, to room: RoomId, as member: TestAccount, in scenario: GuestScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/invite", body: ["user_id": .string(user.rawValue)]),
            as: member
        ).requiring(status: 200..<300, path: "invite")
    }

    /// Whether tuwunel's member event for `user` in `room` carries `is_direct: true`.
    static func isDirect(member user: UserId, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> Bool {
        let root = try await scenario.instance.request(
            RawAdminRequest(
                method: .get,
                path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/state/m.room.member/\(GuestRooms.encoded(user.rawValue))"),
            as: member
        ).requiring(status: 200..<300, path: "member state").document().root
        return (try? root.decode(Bool.self, at: "is_direct")) == true
    }

    /// Waits until the guest's store holds `room` direct (`direct_held`); the inviter's user ID.
    static func waitForHeld(_ room: RoomId, of run: GuestRun) async throws -> String {
        let readers = try run.scenario.readers(of: run.account)
        return try await eventuallyFinds("the guest holds the chat direct", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(HeldDirectProbe.inviter, room.rawValue) }.value.first
        }
    }

    /// Waits until the account's `m.direct` on the server lists `rooms` under `user`; the rooms it lists there.
    static func waitForDirect(_ rooms: [RoomId], under user: UserId, run: GuestRun) async throws -> [String] {
        let instance = run.scenario.instance
        let account = TestAccount(userID: run.row.userId, deviceID: run.row.deviceId, accessToken: run.tokenText, password: "")
        return try await eventuallyFinds("m.direct lists both rooms", timeout: .seconds(90)) {
            let response = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(GuestRooms.encoded(run.row.userId.rawValue))/account_data/m.direct"),
                as: account)
            guard response.status == 200, let listed = try? response.document().root.decode([String].self, at: JSONKey(user.rawValue)) else {
                return nil
            }
            return Set(rooms.map(\.rawValue)).isSubset(of: Set(listed)) ? listed : nil
        }
    }
}

/// A held direct chat's inviter.
private enum HeldDirectProbe: StoreQuery {
    /// By room ID.
    case inviter

    /// The room ID.
    typealias Bindings = String
    /// The inviter's user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.user_id FROM direct_held AS d JOIN room_ref AS r ON r.room_nid = d.room_nid
        JOIN user_ref AS u ON u.user_nid = d.inviter_nid WHERE r.room_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
