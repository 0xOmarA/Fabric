import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// The users a sync response's membership events are about, as its head hands them to the device lists' read-once rule
/// (`DeviceTracker.markChanged`; the owner's report of 2026-11-17: his server names a person in `device_lists.changed`
/// for each display name change). The rooms are members of the fan-out object, never head sections, so the head read
/// none of them and the set was always empty: every naming was read at once, three reads for one rename on Synapse.
struct HeadMembershipUsersTests {
    /// A response naming Bob, with his rename in one joined room's timeline: the head says the response carries a
    /// membership event of Bob's. The same rooms in a response that names no one are not read for it.
    @Test func aResponseNamingSomeoneReadsTheMembershipEventsOfItsJoinedRooms() throws {
        // Arrange
        let bob = "@bob:example.org"
        let bobId = try UserId(bob)
        let rooms = [
            RoomEntry(
                group: "join", id: "!a:example.org",
                value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m1"), SyncBodies.member(bob, id: "$rename")])),
            RoomEntry(group: "join", id: "!b:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m2")])),
        ]
        let lists = JSONObject.Member(key: "device_lists", value: ["changed": [.string(bob)], "left": []])
        let naming = SyncBodies.response(rooms: rooms, roomsFirst: true, headSections: [lists])
        let silent = SyncBodies.response(rooms: rooms, roomsFirst: true)

        // Act
        let named = try Self.head(of: naming)
        let unnamed = try Self.head(of: silent)

        // Assert
        #expect(named.keyMetadata.membershipEventUsers == [bobId])
        #expect(unnamed.keyMetadata.membershipEventUsers.isEmpty)
    }

    /// The head of `body`, read as the sync engine reads it.
    static func head(of body: [UInt8]) throws -> ResponseHead {
        let reader = try JSONStreamReader(body: .memory(body), layout: try SyncBodies.incremental().budget.streamLayout)
        return try ResponseHead.read(reader, handling: .discard, budget: .standard)
    }
}
