@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// What the Directories page lists: Rooms' narrowing and meta line, and People's merge.
@MainActor
struct DirectoriesPageTextTests {
    /// Each typed word must appear in the room's name, address or topic, case and accents aside; the order holds.
    @Test func roomsNarrowToEveryTypedWord() throws {
        // Arrange
        let rooms = try [
            Self.room("!a:fabric.test", name: "Climbing Club", topic: "Weekend crags"),
            Self.room("!b:fabric.test", name: "Café Owners", alias: "#cafe:fabric.test"),
            Self.room("!c:fabric.test", name: nil, topic: "Bouldering at the club"),
        ]

        // Act
        let club = DirectoriesRoomText.filtered(rooms, by: "CLUB").map(\.id.rawValue)
        let cafe = DirectoriesRoomText.filtered(rooms, by: "cafe").map(\.id.rawValue)
        let both = DirectoriesRoomText.filtered(rooms, by: "club weekend").map(\.id.rawValue)
        let none = DirectoriesRoomText.filtered(rooms, by: "zzz")
        let blank = DirectoriesRoomText.filtered(rooms, by: "  ").count

        // Assert
        #expect(club == ["!a:fabric.test", "!c:fabric.test"])
        #expect(cafe == ["!b:fabric.test"])
        #expect(both == ["!a:fabric.test"])
        #expect(none.isEmpty)
        #expect(blank == 3)
    }

    /// The meta line reads the standing, the members and the topic on one line; the name falls back to the address,
    /// then the ID.
    @Test func aRowReadsItsNameMembersAndTopic() throws {
        // Arrange
        let topical = try Self.room("!a:fabric.test", name: "Lounge", topic: "Open chat\nall day", members: 1204)
        let bare = try Self.room("!b:fabric.test", name: nil, alias: "#bare:fabric.test", members: 1)
        let unnamed = try Self.room("!c:fabric.test", name: nil, members: 2)

        // Act
        let detail = DirectoriesRoomText.detail(of: topical)
        let standing = DirectoriesRoomText.detail(of: bare, caption: "Request sent")
        let names = [topical, bare, unnamed].map(DirectoriesRoomText.name(of:))

        // Assert
        #expect(detail == "1,204 members  ·  Open chat all day")
        #expect(standing == "Request sent  ·  1 member")
        #expect(names == ["Lounge", "#bare:fabric.test", "!c:fabric.test"])
    }

    /// The own card leads when it matches, each person shows once, and a known person without a photo takes the server's.
    @Test func peopleMergeOwnKnownAndServerOnce() throws {
        // Arrange
        let own = try SearchPerson(user: UserId("@me:fabric.test"), name: "Omar Abdulla")
        let ada = try SearchPerson(user: UserId("@ada:fabric.test"), name: "Ada")
        let photo = try MxcUri("mxc://fabric.test/ada")
        let serverAda = try SearchPerson(user: UserId("@ada:fabric.test"), name: "Ada L.", photo: photo)
        let bob = try SearchPerson(user: UserId("@bob:fabric.test"), name: "Bob")

        // Act
        let everyone = DirectoriesPeople.merge(own: own, known: [ada], directory: [serverAda, bob], text: "")
        let searched = DirectoriesPeople.merge(own: own, known: [ada], directory: [bob], text: "ada")
        let byLocalPart = DirectoriesPeople.merge(own: own, known: [], directory: [], text: "me")

        // Assert
        #expect(everyone.map(\.user.rawValue) == ["@me:fabric.test", "@ada:fabric.test", "@bob:fabric.test"])
        #expect(everyone[1].name == "Ada" && everyone[1].photo == photo)
        #expect(searched.map(\.user.rawValue) == ["@ada:fabric.test", "@bob:fabric.test"])
        #expect(byLocalPart.map(\.user.rawValue) == ["@me:fabric.test"])
    }

    /// Joined rooms lead by name, the directory's others keep its order, and a room in both shows once, as listed.
    @Test func joinedRoomsLeadByNameThenTheDirectory() throws {
        // Arrange
        let reference = try Self.room("!ref:fabric.test", name: "design-reference", members: 1)
        let storedLounge = try Self.room("!lounge:fabric.test", name: "Lounge", members: 2)
        let listedLounge = try Self.room("!lounge:fabric.test", name: "Lounge", topic: "Open chat", members: 9)
        let zoo = try Self.room("!zoo:fabric.test", name: "Zoo")
        let art = try Self.room("!art:fabric.test", name: "Art")

        // Act
        let merged = DirectoriesRoomText.merged(joined: [storedLounge, reference], directory: [zoo, listedLounge, art])

        // Assert
        #expect(merged.map(\.id.rawValue) == ["!ref:fabric.test", "!lounge:fabric.test", "!zoo:fabric.test", "!art:fabric.test"])
        #expect(merged[1].memberCount == 9)
    }

    /// A public room of these parts.
    private static func room(
        _ id: String, name: String?, alias: String? = nil, topic: String? = nil, members: Int = 3
    ) throws -> PublicRoomSummary {
        PublicRoomSummary(
            id: try RoomId(id), name: name.map { UserText($0) }, topic: topic.map { UserText($0) }, alias: try alias.map { try RoomAlias($0) },
            memberCount: members, worldReadable: false, joinRule: nil)
    }
}
