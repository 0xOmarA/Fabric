import FabricCore
import Foundation
import Testing

@testable import FabricRichText

/// The links Copy Link and Copy Link to Conversation hand out (spec appendices, "matrix.to navigation" and "Routing"):
/// encoded components, `via` in the order given, the canonical alias for a room that has one.
struct PermalinkTests {
    @Test(arguments: [
        "https://matrix.to/#/!room:a.example/$event/extra",
        "https://matrix.to/#/@person:a.example/$event",
        "matrix:roomid/room:a.example/not-an-event/event",
        "matrix:roomid/room:a.example/e/event/e/extra",
        "matrix:u/person:a.example/e/event",
    ])
    func malformedMessagePathsCannotFallBackToAnotherDestination(_ link: String) {
        // Arrange
        let text = link
        // Act
        let target = MatrixLink.parse(text)
        // Assert
        #expect(target == nil)
    }

    /// A version 3 event ID holds `/` and `+`: the permalink encodes both, and reads back as the full event of the room
    /// with its servers in order.
    @Test func eventPermalinkEncodesASlashAndAPlusAndReadsBack() throws {
        // Arrange
        let room = try RoomId("!opaqueRoomIdOfVersion12")
        let event = try EventId("$acR1l0raoZnm60CBwAVgqbZqoO/mYU81xysh1u7XcJk+x")
        let via = [try ServerName("a.example"), try ServerName("b.example:8448")]

        // Act
        let link = try #require(Permalink.event(event, in: room, via: via))

        // Assert
        #expect(link == "https://matrix.to/#/!opaqueRoomIdOfVersion12/$acR1l0raoZnm60CBwAVgqbZqoO%2FmYU81xysh1u7XcJk%2Bx?via=a.example&via=b.example:8448")
        #expect(MentionTarget.fromLink(link) == .event(.id(room), event, via: via))
    }

    /// An event or room ID a server chose outside the identifier grammar has no link, and a link that names one (as a
    /// lenient writer would encode it) names nothing when read: a newline, a control character, a space, a non-ASCII
    /// scalar, in the event and in the room, each an ID the lenient identifier types hold (the breach: the event ID with a
    /// newline that the hostile-identifier suite sends became a link in every program's result and in Copy Link). A NUL
    /// and more than 255 bytes the types refuse outright, so no such ID reaches a link.
    @Test(arguments: ["$with\nnewline", "$with\u{7}bell", "$with space", "$caf\u{E9}", "$with\u{202E}override"])
    func malformedIdentifiersHaveNoLinkAndReadAsNone(_ malformed: String) throws {
        // Arrange
        let goodRoom = try RoomId("!room:a.example")
        let goodEvent = try EventId("$event")
        let badEvent = try EventId(malformed)
        let badRoom = try RoomId("!" + malformed.dropFirst())
        let encodedEvent = "https://matrix.to/#/!room:a.example/" + (malformed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        let encodedRoom = "https://matrix.to/#/" + ("!" + malformed.dropFirst()).addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "/$event"

        // Act
        let eventLink = Permalink.event(badEvent, in: goodRoom, via: [])
        let roomLink = Permalink.event(goodEvent, in: badRoom, via: [])
        let readEvent = MentionTarget.fromLink(encodedEvent)
        let readRoom = MentionTarget.fromLink(encodedRoom)
        let readURI = MentionTarget.fromLink("matrix:roomid/room:a.example/e/" + String(malformed.dropFirst()).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)

        // Assert
        #expect(eventLink == nil)
        #expect(roomLink == nil)
        #expect(readEvent == nil)
        #expect(readRoom == nil)
        #expect(readURI == nil)
        #expect(Permalink.event(goodEvent, in: goodRoom, via: []) != nil)
        #expect(throws: IdentifierError.self) { try EventId("$with\u{0}nul") }
        #expect(throws: IdentifierError.self) { try EventId("$" + String(repeating: "a", count: 255)) }
    }

    /// A room with a canonical alias is linked by the alias, which routes by itself, so no `via` is written.
    @Test func roomPermalinkUsesTheCanonicalAliasWithoutVia() throws {
        // Arrange
        let room = try RoomId("!r:a.example")
        let alias = try RoomAlias("#plans:a.example")

        // Act
        let link = Permalink.room(room, canonicalAlias: alias, via: [try ServerName("b.example")])

        // Assert
        #expect(link == "https://matrix.to/#/%23plans:a.example")
        #expect(MentionTarget.fromLink(link) == .room(.alias(alias), via: []))
    }

    /// A room without an alias is linked by its ID with its servers.
    @Test func roomPermalinkUsesIdAndViaWithoutAlias() throws {
        // Arrange
        let room = try RoomId("!r/x:a.example")
        let via = [try ServerName("a.example"), try ServerName("b.example")]

        // Act
        let link = Permalink.room(room, canonicalAlias: nil, via: via)

        // Assert
        #expect(link == "https://matrix.to/#/!r%2Fx:a.example?via=a.example&via=b.example")
        #expect(MentionTarget.fromLink(link) == .room(.id(room), via: via))
    }
}
