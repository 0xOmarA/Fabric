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

/// A guest's continuity loss (DC 6.8, 9.10): `/joined_rooms` is not on the module's list, so each room the skeleton
/// leaves out is settled from the guest's own member state.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestContinuityIntegrationTests {
    /// After a forced continuity loss three rooms are absent from the skeleton (the proxy deletes them from each of its
    /// room sections): one a member removed the guest from (the proxy also deletes it from every later continuation's
    /// `leave` and `invite` sections, the poll in flight being ended by a message first, so no `/sync` tells the guest;
    /// its member read answers `leave`, the room becomes left), one the proxy cut from the skeleton while the guest is
    /// still joined (`join`, stays joined), and one whose member read the proxy answers 500 (stays joined). The log
    /// holds one `GET /rooms/{roomId}/state/m.room.member/{userId}` per absent room and no `/joined_rooms`.
    @Test func guestContinuityLossSettlesAbsentRoomsFromTheOwnMemberState() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let removed = try await GuestRooms.joinOne(run, member: member)
            let cut = try await GuestRooms.joinOne(run, member: member)
            let failing = try await GuestRooms.joinOne(run, member: member)
            let proxy = scenario.proxy
            let sync = "^/_matrix/client/v3/sync$"
            let unknownPosition = ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN_POS", "error": "Unknown position"]))
            try await proxy.addRule(
                ProxyMatch(path: sync, since: .absent, token: run.tokenText),
                .rewrite(GuestContinuity.absence(of: [removed, cut, failing])))
            try await proxy.addRule(
                ProxyMatch(method: .get, path: GuestContinuity.memberReadPattern(of: failing), token: run.tokenText),
                .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "injected"])), forward: .never), times: 1)
            try await proxy.addRule(
                ProxyMatch(path: sync, since: .present, token: run.tokenText), .rewrite(GuestContinuity.absence(of: [removed], from: ["leave", "invite"])))
            let before = try await GuestRooms.send("before the removal", in: cut, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([before], of: run)
            try await GuestContinuity.kick(run.row.userId, from: removed, as: member, scenario: scenario)
            let quiet = try await GuestRooms.send("after the removal", in: cut, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([quiet], of: run)
            let mark = try await proxy.logMark()

            // Act
            try await proxy.addRule(ProxyMatch(path: sync, since: .present, token: run.tokenText), .replace(unknownPosition, forward: .never), times: 3)
            _ = try await GuestRooms.send("wake", in: cut, as: member, scenario: scenario)
            let held = try await GuestContinuity.waitUntilLeft(removed, of: run)
            try await run.waitForSync(after: try await proxy.logMark())
            let log = try await proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            await run.stop()

            // Assert
            #expect(!held.contains(removed))
            #expect(held.contains(cut))
            #expect(held.contains(failing))
            let reads = log.filter { $0.method == "GET" && $0.path.contains("/state/m.room.member/") }.compactMap { $0.path.removingPercentEncoding }
            let user = run.row.userId.rawValue
            #expect(reads.sorted() == [removed, cut, failing].map { "/_matrix/client/v3/rooms/\($0.rawValue)/state/m.room.member/\(user)" }.sorted())
            #expect(log.filter { $0.path.hasSuffix("/joined_rooms") }.isEmpty)
        }
    }
}

/// The steps of the continuity scenario.
enum GuestContinuity {
    /// Deletes `rooms` from every section of a `/sync` answer named in `sections`, so a room a profile also lists in
    /// another section (the `hostile` sweep copies joined rooms into `invite`) is absent too.
    static func absence(of rooms: [RoomId], from sections: [String] = ["join", "invite", "leave", "knock"]) -> [JSONRewrite] {
        rooms.flatMap { room in sections.map { JSONRewrite.delete(path: "rooms/\($0)/\(room.rawValue)") } }
    }

    /// A path pattern matching the guest's member read in `room`, encoded or not.
    static func memberReadPattern(of room: RoomId) -> String {
        let localpart = room.rawValue.dropFirst().split(separator: ":").first.map(String.init) ?? room.rawValue
        return NSRegularExpression.escapedPattern(for: localpart) + ".*/state/m\\.room\\.member/"
    }

    /// Removes `user` from `room` as `member`.
    static func kick(_ user: UserId, from room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/kick", body: ["user_id": .string(user.rawValue)]),
            as: member
        ).requiring(status: 200..<300, path: "kick")
    }

    /// Waits until the guest's store no longer holds `room` as joined or invited and returns what it holds.
    static func waitUntilLeft(_ room: RoomId, of run: GuestRun) async throws -> [RoomId] {
        let reads = GuestStoreReads(paths: run.scenario.paths, profile: .host)
        let account = run.account
        return try await eventuallyFinds("the removed room is settled as left", timeout: .seconds(120)) {
            let held = try await reads.joinedOrInvitedRooms(of: account)
            return held.contains(room) ? nil : held
        }
    }
}
