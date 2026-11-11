import FabricTestDoubles
import Testing

/// `SyntheticTimelineDigester`: the digest a seeded store is compared by changes with every field it covers, so a store
/// that lost or changed one field never digests like the timeline it was seeded from.
struct SyntheticTimelineDigestTests {
    /// One room row: index 3, its ID, its name and its last activity.
    static func room(
        index: Int = 3, roomId: String = "!r3:example.org", name: String = "Room 3", lastActivity: Int64? = 1_700_000_000_000
    ) -> SyntheticTimelineDigest {
        var digester = SyntheticTimelineDigester()
        digester.addRoom(index: index, roomId: roomId, name: name, lastActivityMilliseconds: lastActivity)
        return digester.finish()
    }

    /// One event row of room 3.
    static func event(
        roomIndex: Int = 3, position: Int = 7, eventId: String = "$e7", sender: String = "@ann:example.org",
        timestamp: Int64 = 1_700_000_000_007, body: String = "hello"
    ) -> SyntheticTimelineDigest {
        var digester = SyntheticTimelineDigester()
        digester.addEvent(
            roomIndex: roomIndex, position: position, eventId: eventId, sender: sender, originServerTimestamp: timestamp, body: body)
        return digester.finish()
    }

    /// A room that differs in its index alone, its ID, its name, its last activity, or in having none, digests to
    /// another room hash; the event hash stays the empty one, since no event was added.
    @Test func roomDigestChangesWithEveryFieldOfTheRoom() {
        // Arrange
        let base = Self.room()

        // Act
        let changed = [
            Self.room(index: 4), Self.room(roomId: "!r4:example.org"), Self.room(name: "Room 4"),
            Self.room(lastActivity: 1_700_000_000_001), Self.room(lastActivity: nil),
        ]

        // Assert
        #expect(Self.room() == base)
        for other in changed {
            #expect(other.rooms != base.rooms, "\(other) against \(base)")
            #expect(other.events == base.events)
        }
        #expect(Set(changed.map(\.rooms)).count == changed.count)
    }

    /// An event that differs in its room, its position, its ID, its sender, its timestamp or its body digests to
    /// another event hash and leaves the room hash alone.
    @Test func eventDigestChangesWithEveryFieldOfTheEvent() {
        // Arrange
        let base = Self.event()

        // Act
        let changed = [
            Self.event(roomIndex: 4), Self.event(position: 8), Self.event(eventId: "$e8"), Self.event(sender: "@ben:example.org"),
            Self.event(timestamp: 1_700_000_000_008), Self.event(body: "hello!"),
        ]

        // Assert
        #expect(Self.event() == base)
        for other in changed {
            #expect(other.events != base.events, "\(other) against \(base)")
            #expect(other.rooms == base.rooms)
        }
        #expect(Set(changed.map(\.events)).count == changed.count)
    }
}
