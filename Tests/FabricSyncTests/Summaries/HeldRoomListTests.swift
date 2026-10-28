import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The rooms the list holds after a removal or a ban (DC 10.5; owner decision 16, answer 18), applied through the
/// real `RoomStateIngest` and list-order projection. Weaker oracle: the expected rows follow the design's rule; the
/// server-side counterpart is `HeldRoomRuntimeTests` over tuwunel.
@Suite(.scratchDirectory)
struct HeldRoomListTests {
    /// A removal with a reason and a ban, each over a join, stay listed as held rooms with their kind, sender and
    /// reason, in their sections by activity; a room the user left stays out.
    @Test func removalAndBanOverAJoinAreHeldWithKindSenderAndReason() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let kicked = RoomID.make("kicked")
        let banned = RoomID.make("banned")
        let left = RoomID.make("left")
        for room in [kicked, banned, left] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }

        // Act
        try await fixture.leave(kicked, [try Self.own("leave", sender: "@alice:example.org", reason: "spam", previous: "join", id: "$k", in: kicked)])
        try await fixture.leave(banned, [try Self.own("ban", sender: "@alice:example.org", reason: nil, previous: "join", id: "$b", in: banned)])
        try await fixture.leave(left, [try Self.own("leave", sender: "@me:example.org", reason: nil, previous: "join", id: "$l", in: left)])
        let rows = try await fixture.list()
        let holds = try await fixture.read { snapshot throws(StoreFailure) in
            var holds: [RoomHold] = []
            for room in [kicked, banned, left] {
                holds.append(try RoomFacts(account: SummaryFixture.me).hold(of: room, in: snapshot))
            }
            return holds
        }

        // Assert
        #expect(Set(rows.map(\.room)) == [kicked, banned])
        #expect(rows.first { $0.room == kicked }?.standing == .held(.removed))
        #expect(rows.first { $0.room == banned }?.standing == .held(.banned))
        #expect(holds[0] == .held(HeldRoom(kind: .removed, sender: SummaryFixture.alice, reason: "spam")))
        #expect(holds[1] == .held(HeldRoom(kind: .banned, sender: SummaryFixture.alice, reason: nil)))
        #expect(holds[2] == .notHeld)
    }

    /// Without `unsigned.prev_content` the stored membership before the event decides: a removal from a joined room
    /// is held, while a revoked invite (a leave by another user over an invite) and a ban of a room never joined are
    /// not; a stated `prev_content` decides over the store.
    @Test func previousMembershipComesFromPrevContentElseFromTheStore() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let joined = RoomID.make("joined")
        let invited = RoomID.make("invited")
        let unseen = RoomID.make("unseen")
        let stated = RoomID.make("stated")
        try await fixture.join(joined, state: try SummaryState.room(joined))
        try await fixture.invite(
            invited, stripped: [#"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#])

        // Act
        try await fixture.leave(joined, [try Self.own("leave", sender: "@alice:example.org", reason: nil, previous: nil, id: "$j", in: joined)])
        try await fixture.leave(invited, [try Self.own("leave", sender: "@bob:example.org", reason: nil, previous: nil, id: "$i", in: invited)])
        try await fixture.leave(unseen, [try Self.own("ban", sender: "@bob:example.org", reason: nil, previous: nil, id: "$u", in: unseen)])
        try await fixture.leave(stated, [try Self.own("ban", sender: "@bob:example.org", reason: "gone", previous: "join", id: "$s", in: stated)])
        let rows = try await fixture.list()

        // Assert
        #expect(Set(rows.map(\.room)) == [joined, stated])
        #expect(rows.allSatisfy { $0.standing != .member })
    }

    /// An unban turns a held ban into a held removal with the unban's sender and reason; a new invite turns the held
    /// room into an invite row; a join of another held room makes it a member's row again.
    @Test func unbanMakesItRemovedAndInviteOrJoinEndTheHold() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let banned = RoomID.make("banned")
        let kicked = RoomID.make("kicked")
        for room in [banned, kicked] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.leave(banned, [try Self.own("ban", sender: "@alice:example.org", reason: "spam", previous: "join", id: "$b1", in: banned)])
        try await fixture.leave(kicked, [try Self.own("leave", sender: "@alice:example.org", reason: nil, previous: "join", id: "$k1", in: kicked)])

        // Act
        try await fixture.leave(banned, [try Self.own("leave", sender: "@bob:example.org", reason: "appeal", previous: "ban", id: "$b2", in: banned)])
        let unbanned = try await fixture.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: SummaryFixture.me).hold(of: banned, in: snapshot)
        }
        try await fixture.invite(
            banned, stripped: [#"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#])
        try await fixture.state(kicked, [try Self.own("join", sender: "@me:example.org", reason: nil, previous: "leave", id: "$k2", in: kicked)])
        let rows = try await fixture.list()
        let holds = try await fixture.read { snapshot throws(StoreFailure) in
            var holds: [RoomHold] = []
            for room in [banned, kicked] {
                holds.append(try RoomFacts(account: SummaryFixture.me).hold(of: room, in: snapshot))
            }
            return holds
        }

        // Assert
        #expect(unbanned == .held(HeldRoom(kind: .removed, sender: SummaryFixture.bob, reason: "appeal")))
        #expect(rows.first { $0.room == banned }?.section == .invites)
        #expect(rows.first { $0.room == kicked }?.standing == .member)
        #expect(rows.allSatisfy { $0.standing == .member })
        #expect(holds == [.notHeld, .notHeld])
    }

    /// A `rooms.leave` delta whose `state_after` lacks the user's member event, which its timeline carries, is decided
    /// by the membership read back from the server: a removal (reason "spam") and a ban by Alice, each over a join, are
    /// held with the timeline event's sender and reason, while the user's own leave read back the same way is not.
    @Test func removalOnlyInTheTimelineIsHeldWhenTheMembershipIsReadBack() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let kicked = RoomID.make("kicked")
        let banned = RoomID.make("banned")
        let left = RoomID.make("left")
        for room in [kicked, banned, left] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }

        // Act
        try await fixture.leave(
            kicked, timeline: [try Self.own("leave", sender: "@alice:example.org", reason: "spam", previous: "join", id: "$k", in: kicked)],
            readBack: .left)
        try await fixture.leave(
            banned, timeline: [try Self.own("ban", sender: "@alice:example.org", reason: nil, previous: "join", id: "$b", in: banned)],
            readBack: .banned)
        try await fixture.leave(
            left, timeline: [try Self.own("leave", sender: "@me:example.org", reason: nil, previous: "join", id: "$l", in: left)], readBack: .left)
        let rows = try await fixture.list()
        let holds = try await fixture.read { snapshot throws(StoreFailure) in
            var holds: [RoomHold] = []
            for room in [kicked, banned, left] {
                holds.append(try RoomFacts(account: SummaryFixture.me).hold(of: room, in: snapshot))
            }
            return holds
        }

        // Assert
        #expect(Set(rows.map(\.room)) == [kicked, banned])
        #expect(
            holds == [
                .held(HeldRoom(kind: .removed, sender: SummaryFixture.alice, reason: "spam")),
                .held(HeldRoom(kind: .banned, sender: SummaryFixture.alice, reason: nil)), .notHeld,
            ])
    }

    /// Remove from List drops a held room with no request, schedules its history for the forgotten-room compaction
    /// and leaves a room that is not held as it is; the room stays out when the projection writes it again.
    @Test func removeFromListDropsTheHeldRoomAndSchedulesItsCompaction() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let kicked = RoomID.make("kicked")
        let joined = RoomID.make("joined")
        for room in [kicked, joined] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.leave(kicked, [try Self.own("leave", sender: "@alice:example.org", reason: nil, previous: "join", id: "$k", in: kicked)])

        // Act
        let drops = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            [try HeldRooms.drop(kicked, in: &txn), try HeldRooms.drop(joined, in: &txn)]
        }.value
        try await fixture.touch(.membership, scope: .room(kicked))
        let rows = try await fixture.list().map(\.room)
        let scheduled = try await fixture.read { snapshot throws(StoreFailure) in
            try JobMarks.next(job: CompactionJob.name, limit: 10, in: snapshot).compactMap { String(validating: $0.item, as: UTF8.self) }
        }

        // Assert
        #expect(drops == [.dropped, .notHeld])
        #expect(rows == [joined])
        #expect(scheduled == [kicked.rawValue])
    }

    /// The user's own member event in `room`: `membership` sent by `sender` with an optional reason and an optional
    /// `unsigned.prev_content` membership.
    private static func own(
        _ membership: String, sender: String, reason: String?, previous: String?, id: String, in room: RoomId
    ) throws -> Decoded<TimelineEvent> {
        let reasonMember = reason.map { #","reason":"\#($0)""# } ?? ""
        let unsigned = previous.map { #","unsigned":{"prev_content":{"membership":"\#($0)"}}"# } ?? ""
        return try RoomEvents.decode(
            """
            {"event_id":"\(id)","type":"m.room.member","state_key":"@me:example.org","sender":"\(sender)",\
            "origin_server_ts":1700000000001,"content":{"membership":"\(membership)"\(reasonMember)}\(unsigned)}
            """, in: room)
    }
}
