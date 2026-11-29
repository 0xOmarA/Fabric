import AppKit
import FabricCore
import FabricPresentation
import FabricSearch
import Testing

@testable import FabricUI

/// What a search row marks (DESIGN.md 3.6.3, `searchMatchFill`): the words that matched, as the message search and
/// the directories matched them, never a fragment inside another word (the owner's reports of 2026-11-16; spec M9,
/// M17, M24, M26).
@MainActor
struct SearchMarkingTests {
    /// A message card's body for "search" marks "search" and the whole word "Searching", not the "search" inside
    /// "research"; for "a" it marks the word "a" and none of the other seven letters a; a conversation's name for "s"
    /// marks the "S" of "Sales" and nothing inside "Design" or "Bass". Mistake caught: the old marking of every
    /// case-insensitive substring (a letter marked wherever it stands).
    @Test func rowsMarkWordBeginningsNeverFragments() throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let body = "Research on search: Searching a database"
        let name = "Sales Design Bass"

        // Act
        let search = try Self.marked(SearchMarking.marked(body, marks: ["search"], attributes: [.font: font], bold: font))
        let letter = try Self.marked(SearchMarking.marked(body, marks: ["a"], attributes: [.font: font], bold: font))
        let room = try Self.marked(SearchMarking.marked(name, marks: ["s"], rule: .name, attributes: [.font: font], bold: font))

        // Assert
        #expect(search == ["search", "Searching"])
        #expect(letter == ["a"])
        #expect(room == ["S"])
    }

    /// A conversation's name as every search row draws it (DESIGN 3.6.2, 3.6.3; `SearchMarking.conversationName`): "s"
    /// marks the "S" of "Sales", one letter at a word's beginning as the directory matches it; "road" marks nothing in
    /// "Q3 Planning", so the row adds the address it was offered by, `#roadmap:example.org`, with "road" marked and
    /// the server part unmarked; "plan" marks the name and adds no address. Mistakes caught: a row marking a name by the
    /// message rule (one letter marking nothing, the panel's fault on develop), the matching address left out.
    @Test func conversationRowsMarkTheNameOrTheAddressThatMatched() throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let sales = SearchConversation(
            room: try RoomId("!sales:example.org"), name: "Sales", mark: .publicRoom, line: .members(3), membership: .joined, encrypted: false)
        let q3 = SearchConversation(
            room: try RoomId("!q3:example.org"), name: "Q3 Planning", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false,
            addresses: ["#roadmap:example.org"])
        let title = { (conversation: SearchConversation, query: String) in
            SearchMarking.conversationName(conversation, query: query, attributes: [.font: font], bold: font, addressColour: FabricColor.color(.metaText))
        }

        // Act
        let letter = title(sales, "s")
        let address = title(q3, "road")
        let name = title(q3, "plan")

        // Assert
        #expect(try Self.marked(letter) == ["S"])
        #expect(address.string == "Q3 Planning  #roadmap:example.org")
        #expect(try Self.marked(address) == ["road"])
        #expect(name.string == "Q3 Planning")
        #expect(try Self.marked(name) == ["Plan"])
    }

    /// The pieces of `text` drawn on the match fill, in order.
    static func marked(_ text: NSAttributedString) throws -> [String] {
        let attributed = try AttributedString(text, including: \.appKit)
        return attributed.runs.filter { $0.appKit.backgroundColor != nil }.map { String(attributed[$0.range].characters) }
    }
}
