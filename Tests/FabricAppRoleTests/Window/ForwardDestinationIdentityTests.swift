import FabricCore
import FabricUI
import Testing

@testable import FabricAppRole

/// The presentation facts of the forward picker do not make two rooms with the same name look interchangeable, and tell
/// them apart by what a person reads, never by a whole room ID (V1N-3: two 44-character IDs made the menu wider than its
/// sheet).
struct ForwardDestinationIdentityTests {
    @Test func namesakesKeepTheirHandlesAndTwoChatsWithOnePersonRemainDistinct() throws {
        var sam = ConversationChoice(room: try RoomId("!first:example.org"), name: "Sam")
        var other = ConversationChoice(room: try RoomId("!second:example.org"), name: "Sam")
        sam.face = .person(try UserId("@sam:example.org"), photo: nil)
        other.face = .person(try UserId("@samir:example.org"), photo: nil)
        let two = ConversationChoice.display([sam, other])
        #expect(two.map(\.identity) == ["@sam:example.org", "@samir:example.org"])
        other.face = sam.face
        let same = ConversationChoice.display([sam, other])
        #expect(same[0].menuTitle != same[1].menuTitle)
        #expect(same.allSatisfy { $0.menuTitle.contains("@sam:example.org") })
    }

    /// A unique canonical address first, then a unique topic's opening words, then a unique member count, then the last
    /// six characters of the room ID; a name no other conversation has shows alone.
    @Test func duplicatesAreToldApartByWhatAPersonReads() throws {
        let one = try RoomId("!Nih2zd3YF0tje730Kz6ISdCpgVo7gJEuWtg0fKyVBDU")
        let two = try RoomId("!Qx81mVb0Lr5sWq2Zt7nYpK4cHd9eJf3gTu6aRi1oPlM")
        let alias = try RoomAlias("#plans:example.org")
        let aliased = ConversationChoice(room: one, name: "Plans", alias: alias)
        let unaliased = ConversationChoice(room: two, name: "Plans")
        let colliding = ConversationChoice(room: two, name: "Plans", alias: alias)
        let topics = [
            ConversationChoice(room: one, name: "Design archive", topic: "Old reviews and the pictures we kept from them, by month"),
            ConversationChoice(room: two, name: "Design archive", topic: "Moved here from the old server"),
        ]
        let counts = [ConversationChoice(room: one, name: "Design archive", members: 3), ConversationChoice(room: two, name: "Design archive", members: 12)]
        let alike = [ConversationChoice(room: one, name: "Design archive", members: 3), ConversationChoice(room: two, name: "Design archive", members: 3)]

        let mixed = ConversationChoice.display([aliased, unaliased])
        let shared = ConversationChoice.display([aliased, colliding])
        let byTopic = ConversationChoice.display(topics)
        let byCount = ConversationChoice.display(counts)
        let byTail = ConversationChoice.display(alike)
        let unique = ConversationChoice.display([aliased])
        let everyIdentity = (mixed + shared + byTopic + byCount + byTail).compactMap(\.identity)

        #expect(mixed.map(\.identity) == [alias.rawValue, "…i1oPlM"])
        #expect(shared.map(\.identity) == ["…KyVBDU", "…i1oPlM"])
        #expect(byTopic.map(\.identity) == ["Old reviews and the pictures we kept…", "Moved here from the old server"])
        #expect(byCount.map(\.identity) == ["3 members", "12 members"])
        #expect(byTail.map(\.identity) == ["…KyVBDU", "…i1oPlM"])
        #expect(unique.first?.identity == nil)
        #expect(everyIdentity.allSatisfy { $0.count <= 40 && !$0.hasPrefix("!") }, "\(everyIdentity)")
    }
}
