import FabricCore
import FabricJSON
import FabricRichText
import Testing

@testable import FabricNotify

/// An Activity preview's room pills read the room's name, as the transcript's pills do, not its room ID.
struct MentionedRoomsTests {
    /// The rooms a message links by ID are found once each, in order, inside lists and styles too; an alias link is
    /// included with its alias as the destination.
    @Test func roomLinksAreFoundAndNamed() throws {
        // Arrange
        let html = #"<p>See <a href=\"https://matrix.to/#/!a:example.org\">a</a> and <b><a href=\"https://matrix.to/#/!b:example.org\">b</a></b></p>"#
            + #"<ul><li><a href=\"https://matrix.to/#/!a:example.org\">again</a> <a href=\"https://matrix.to/#/#c:example.org\">c</a></li></ul>"#
        let json = #"{"msgtype":"m.text","body":"See a and b","format":"org.matrix.custom.html","formatted_body":""# + html + #""}"#
        let content = try JSONDocument.parse(Array(json.utf8)).root

        // Act
        let rooms = NotificationContentBuilder.mentionedRooms(type: "m.room.message", content: content)
        let names = MentionedNames(people: [:], rooms: ["!a:example.org": UserText("#design")])

        // Assert
        #expect(rooms.map(\.matrixToURL) == ["https://matrix.to/#/!a:example.org", "https://matrix.to/#/!b:example.org", "https://matrix.to/#/%23c:example.org"])
        #expect(names.name(for: .room(.id(try RoomId("!a:example.org")), via: [])) == .known(UserText("#design")))
        #expect(names.name(for: .room(.id(try RoomId("!b:example.org")), via: [])) == .unknown)
    }
}
