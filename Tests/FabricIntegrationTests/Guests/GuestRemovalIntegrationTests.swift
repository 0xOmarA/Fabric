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

/// Removing a guest (EI 1.11, 1.36; ES 1.4.7): the local wipe, and leaves instead of `/logout`.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestRemovalIntegrationTests {
    /// With "Leave conversations" on, the store is wiped, the guest leaves every joined room and declines its invite (a
    /// member reads the guest's membership as `leave` in each, weaker oracle: a tuwunel member stands for nio), the proxy
    /// log holds one leave per room and no `/logout`, and the registry row goes; a second guest removed with it off sends
    /// no request at all; a third whose leave the proxy answers 401 ends the step and its rows go; a soft-logged-out
    /// guest offers only removal without the checkbox.
    @Test func removingAGuestWipesLocallyAndSendsNoLogout() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let rooms = try await GuestRooms.joinAndInvite(run, member: member)
            let quiet = try await run.another()
            let quietRoom = try await GuestRooms.joinOne(quiet, member: member)
            let refused = try await run.another()
            let refusedRoom = try await GuestRooms.joinOne(refused, member: member)
            let ended = try await run.another()
            let endedRow = try await ended.current()
            _ = try await scenario.registry.transition(ended.account, from: endedRow.sequence, to: .softLoggedOut(.serverRequested))
            let removal = run.runtime.guestRemoval()
            let mark = try await scenario.proxy.logMark()

            // Act
            let offered = await removal.confirmation(of: run.account)
            let removed = await removal.remove(run.account, consent: DestructiveConsent(confirming: .account(run.account)), leaveConversations: true)
            try await GuestRooms.waitUntilGone(run.account, in: scenario)
            let quietMark = try await scenario.proxy.logMark()
            _ = await removal.remove(quiet.account, consent: DestructiveConsent(confirming: .account(quiet.account)), leaveConversations: false)
            try await GuestRooms.waitUntilGone(quiet.account, in: scenario)
            let quietLog = try await scenario.proxy.log(since: quietMark).filter { $0.accessToken == quiet.tokenText }
            try await scenario.proxy.addRule(
                ProxyMatch(path: "/leave$"), .replace(ReplacementResponse(status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN"])), forward: .never),
                times: 1)
            _ = await removal.remove(refused.account, consent: DestructiveConsent(confirming: .account(refused.account)), leaveConversations: true)
            try await GuestRooms.waitUntilGone(refused.account, in: scenario)
            let endedOffer = await removal.confirmation(of: ended.account)
            let log = try await scenario.proxy.log(since: mark)
            let leaves = log.filter { $0.method == "POST" && $0.path.hasSuffix("/leave") && $0.accessToken == run.tokenText }
            let logouts = log.filter { $0.path == "/_matrix/client/v3/logout" }
            var memberships: [String] = []
            for room in rooms {
                memberships.append(try await GuestRooms.membership(of: run.row.userId, in: room, as: member, scenario: scenario))
            }
            let quietMembership = try await GuestRooms.membership(of: quiet.row.userId, in: quietRoom, as: member, scenario: scenario)
            let directory = FileManager.default.fileExists(atPath: StoreLocation(root: scenario.paths, account: run.account).paths.directory.path(percentEncoded: false))
            await run.stop()

            // Assert
            #expect(offered == .guest(leaveConversations: .offered))
            #expect(Self.started(removed), "\(removed)")
            #expect(Set(leaves.compactMap { $0.path.removingPercentEncoding }) == Set(rooms.map { "/_matrix/client/v3/rooms/\($0.rawValue)/leave" }))
            #expect(leaves.count == rooms.count)
            #expect(logouts.isEmpty)
            #expect(memberships == Array(repeating: "leave", count: rooms.count))
            #expect(quietLog.isEmpty)
            #expect(quietMembership == "join")
            #expect(!directory)
            #expect(refusedRoom != quietRoom)
            #expect(endedOffer == .endedGuest)
        }
    }

    /// Whether a removal entered the journal.
    private static func started(_ outcome: GuestRemovalOutcome) -> Bool {
        if case .removalStarted = outcome {
            return true
        }
        return false
    }
}

/// Rooms a member sets up for a guest.
enum GuestRooms {
    /// Two rooms that allow guests, which the guest joins through its production membership command, and one the member
    /// invites it to; waits until the store shows them.
    static func joinAndInvite(_ run: GuestRun, member: TestAccount) async throws -> [RoomId] {
        let first = try await createRoom(as: member, in: run.scenario)
        let second = try await createRoom(as: member, in: run.scenario)
        let invited = try await createRoom(as: member, in: run.scenario)
        _ = try await run.scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(encoded(invited.rawValue))/invite", body: ["user_id": .string(run.row.userId.rawValue)]),
            as: member)
        for room in [first, second] {
            try await join(room, run: run)
        }
        try await waitForRooms([first, second, invited], of: run)
        return [first, second, invited]
    }

    /// One room the guest joins.
    static func joinOne(_ run: GuestRun, member: TestAccount) async throws -> RoomId {
        let room = try await createRoom(as: member, in: run.scenario)
        try await join(room, run: run)
        try await waitForRooms([room], of: run)
        return room
    }

    /// A public room with `m.room.guest_access` `can_join`.
    static func createRoom(as member: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = [
            "preset": "public_chat",
            "initial_state": [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Submits the guest's join through the production submitter of its owner.
    static func join(_ room: RoomId, run: GuestRun) async throws {
        let owner = try await run.scenario.owner(of: run.account, in: run.runtime)
        _ = try await owner.submitter.submit(
            try Command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), origin: .ui))
    }

    /// Waits until the guest's store holds `rooms` as joined or invited.
    static func waitForRooms(_ rooms: [RoomId], of run: GuestRun) async throws {
        let reads = GuestStoreReads(paths: run.scenario.paths, profile: .host)
        let account = run.account
        _ = try await eventuallyFinds("the guest's store holds its rooms", timeout: .seconds(60)) {
            let held = try await reads.joinedOrInvitedRooms(of: account)
            return Set(rooms).isSubset(of: Set(held)) ? held : nil
        }
    }

    /// Waits until the registry no longer names `account` (its journal completed).
    static func waitUntilGone(_ account: AccountKey, in scenario: GuestScenario) async throws {
        let registry = scenario.registry
        _ = try await eventuallyFinds("the removed guest's row is gone", timeout: .seconds(90)) {
            try await registry.accounts().contains { $0.key == account } ? nil : true
        }
    }

    /// The membership `user`'s member event states in `room`, read by `member`.
    static func membership(of user: UserId, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> String {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(encoded(room.rawValue))/state/m.room.member/\(encoded(user.rawValue))"),
            as: member)
        return (try? response.document().root.decode(String.self, at: "membership")) ?? "status \(response.status)"
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
