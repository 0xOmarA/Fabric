import FabricCore
import Testing

@testable import FabricRichText

/// A typed `#name` of a joined room, linked at send as a picked room is.
struct TypedRoomLinksTests {
    /// The rooms the tests know.
    static func rooms() throws -> [String: MentionTarget] {
        [
            "all-omars-workspace": .room(.alias(try RoomAlias("#all-omars-workspace:example.org")), via: []),
            "design": .room(.id(try RoomId("!design:example.org")), via: []),
            "design-review": .room(.alias(try RoomAlias("#design-review:example.org")), via: []),
        ]
    }

    /// One paragraph of `inlines`, linked against the known rooms.
    static func linked(_ inlines: [RichInline]) throws -> RichDocument {
        let rooms = try rooms()
        return TypedRoomLinks.linked(RichDocument(blocks: [.paragraph(inlines)])) { rooms[$0] }
    }

    /// A typed name of a known room becomes its mention, shown as typed, with the text around it kept.
    @Test func aKnownNameBecomesItsRoomsMention() throws {
        let target = try #require(try Self.rooms()["all-omars-workspace"])
        #expect(try Self.linked([.text("typed check #all-omars-workspace today")]) == RichDocument(blocks: [.paragraph([
            .text("typed check "), .mention(target, [.text("#all-omars-workspace")]), .text(" today"),
        ])]))
    }

    /// The longest known name wins, and punctuation after it stays text.
    @Test func theLongestKnownNameWins() throws {
        let target = try #require(try Self.rooms()["design-review"])
        #expect(try Self.linked([.text("see #design-review.")]) == RichDocument(blocks: [.paragraph([
            .text("see "), .mention(target, [.text("#design-review")]), .text("."),
        ])]))
    }

    /// Code, a `#` inside a word, an alias, an unknown name and a name running into more letters stay as typed.
    @Test(arguments: [
        [RichInline.styled(.code, [.text("#design")])],
        [.text("a#design")],
        [.text("#design:example.org")],
        [.text("#unknown")],
        [.text("#designs")],
    ])
    func otherTextStaysAsTyped(_ inlines: [RichInline]) throws {
        #expect(try Self.linked(inlines) == RichDocument(blocks: [.paragraph(inlines)]))
    }

    /// A code block keeps its text.
    @Test func aCodeBlockKeepsItsText() throws {
        let rooms = try Self.rooms()
        let document = RichDocument(blocks: [.codeBlock(.unspecified, UserText("#design"))])
        #expect(TypedRoomLinks.linked(document) { rooms[$0] } == document)
        #expect(TypedRoomLinks.names(in: document).isEmpty)
    }

    /// The names asked for are every word edge after a `#` that starts a word, outside code.
    @Test func namesAreEachWordEdgeAfterAHash() {
        let document = RichDocument(blocks: [.paragraph([.text("on #design-review now"), .styled(.code, [.text(" #code")])])])
        #expect(TypedRoomLinks.names(in: document) == ["design", "design-review", "design-review now"])
    }
}
