import FabricCore
import Testing

@testable import FabricRichText

/// The links Copy Link and Copy Link to Conversation hand out (spec appendices, "matrix.to navigation" and "Routing"):
/// encoded components, `via` in the order given, the canonical alias for a room that has one.
struct PermalinkTests {
    /// A version 3 event ID holds `/` and `+`: the permalink encodes both, and reads back as the full event of the room
    /// with its servers in order.
    @Test func eventPermalinkEncodesASlashAndAPlusAndReadsBack() throws {
        // Arrange
        let room = try RoomId("!opaqueRoomIdOfVersion12")
        let event = try EventId("$acR1l0raoZnm60CBwAVgqbZqoO/mYU81xysh1u7XcJk+x")
        let via = [try ServerName("a.example"), try ServerName("b.example:8448")]

        // Act
        let link = Permalink.event(event, in: room, via: via)

        // Assert
        #expect(link == "https://matrix.to/#/!opaqueRoomIdOfVersion12/$acR1l0raoZnm60CBwAVgqbZqoO%2FmYU81xysh1u7XcJk%2Bx?via=a.example&via=b.example:8448")
        #expect(MentionTarget.fromLink(link) == .event(.id(room), event, via: via))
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
