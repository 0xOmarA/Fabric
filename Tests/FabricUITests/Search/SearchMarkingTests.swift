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
    /// A message card's body for "search" marks "search" and the beginning of "Searching", not the "search" inside
    /// "research"; for "a" it marks the word "a" and none of the other seven letters a; a conversation's name for "s"
    /// marks the "S" of "Sales" and nothing inside "Design" or "Bass". Mistake caught: the old marking of every
    /// case-insensitive substring (a letter marked wherever it stands).
    @Test func rowsMarkWordBeginningsNeverFragments() {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let body = "Research on search: Searching a database"
        let name = "Sales Design Bass"

        // Act
        let search = Self.marked(SearchMarking.marked(body, marks: ["search"], attributes: [.font: font], bold: font))
        let letter = Self.marked(SearchMarking.marked(body, marks: ["a"], attributes: [.font: font], bold: font))
        let room = Self.marked(SearchMarking.marked(name, marks: ["s"], rule: .name, attributes: [.font: font], bold: font))

        // Assert
        #expect(search == ["search", "Search"])
        #expect(letter == ["a"])
        #expect(room == ["S"])
    }

    /// The pieces of `text` drawn on the match fill, in order.
    static func marked(_ text: NSAttributedString) -> [String] {
        var pieces: [String] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil {
                pieces.append((text.string as NSString).substring(with: range))
            }
        }
        return pieces
    }
}
