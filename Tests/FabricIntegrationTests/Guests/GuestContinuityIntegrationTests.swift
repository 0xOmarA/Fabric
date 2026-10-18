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
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestContinuityIntegrationTests {
    /// After a forced continuity loss three rooms are absent from the skeleton (the proxy deletes them from its `join` and
    /// `leave` sections): one a member removed the guest from while
    /// the proxy answered the guest's `/sync` continuations with `M_UNKNOWN_POS` (the long poll in flight is ended by a
    /// message first, so no answered `/sync` carries the removal; its member read answers `leave`, the room becomes left), one the proxy cut
    /// from the skeleton while the guest is still joined (`join`, stays joined), and one whose member read the proxy
    /// answers 500 (stays joined). The log holds one `GET /rooms/{roomId}/state/m.room.member/{userId}` per absent room
    /// and no `/joined_rooms`.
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
                .rewrite([
                    .delete(path: "rooms/join/\(cut.rawValue)"), .delete(path: "rooms/join/\(failing.rawValue)"),
                    .delete(path: "rooms/leave/\(removed.rawValue)"),
                ]))
            try await proxy.addRule(
                ProxyMatch(method: .get, path: GuestContinuity.memberReadPattern(of: failing), token: run.tokenText),
                .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "injected"])), forward: .never), times: 1)
            let mark = try await proxy.logMark()
            try await proxy.addRule(ProxyMatch(path: sync, since: .present, token: run.tokenText), .replace(unknownPosition, forward: .never), times: 3)
            let nudge = try await GuestRooms.send("nudge", in: removed, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([nudge], of: run)

            // Act
            try await GuestContinuity.kick(run.row.userId, from: removed, as: member, scenario: scenario)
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
