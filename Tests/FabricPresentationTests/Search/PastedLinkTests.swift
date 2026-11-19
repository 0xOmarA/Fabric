import FabricCore
import FabricPresentation
import FabricRichText
import Foundation
import Testing

/// A link to a message pasted into Fabric (the owner's request of 2026-11-17): the matrix.to form people send, with
/// `via`, and `matrix:` URIs read as a link to a message, a conversation or a person; anything else reads as no link.
/// The search field's panel then offers "Go to message" (or conversation, or profile) as its first row, and choosing it
/// opens that link. Made-up IDs on example.org.
@MainActor
struct PastedLinkTests {
    /// A link to the message `$launch` of `!plans:example.org`.
    static let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"
    /// The reader.
    static let reader = SearchTextReaderStandIn()

    /// matrix.to and `matrix:` forms read by what they link to; text that is not such a link reads as none. Fails if a
    /// message link reads as its conversation, if a broken link reads as one, or if an ordinary web address does.
    @Test func aPastedLinkReadsAsAMessageAConversationOrAPerson() throws {
        // Arrange
        let room = try RoomId("!plans:example.org")
        let via = [try ServerName("example.org")]

        // Act
        let readings = [
            Self.message, "https://matrix.to/#/!plans:example.org?via=example.org", "https://matrix.to/#/@alice:example.org",
            "matrix:roomid/plans:example.org/e/launch?via=example.org", "  \(Self.message)  ",
        ].map(PastedLink.init)
        let none = ["hello", "https://example.org/page", "https://matrix.to/#/nothing", "matrix:x/thing", ""].map(PastedLink.init)

        // Assert
        #expect(readings[0] == .message(MatrixLink(target: .event(.id(room), try EventId("$launch"), via: via), action: nil)))
        #expect(readings[1] == .conversation(MatrixLink(target: .room(.id(room), via: via), action: nil)))
        #expect(readings[2] == .person(MatrixLink(target: .user(try UserId("@alice:example.org")), action: nil)))
        #expect(readings[3] == readings[0])
        #expect(readings[4] == readings[0])
        #expect(none.allSatisfy { $0 == nil })
    }

    /// The search field's panel (both the live one and the one beside it) lists the pasted link first, ahead of the
    /// query row, and choosing that row opens the link. Fails if the link row is missing, is not first, or opens
    /// something else.
    @Test func thePanelOffersGoToMessageFirstForAPastedLink() throws {
        // Arrange
        let link = try #require(PastedLink(Self.message))
        let reading = Self.reader.read(Self.message, caret: (Self.message as NSString).length)

        // Act
        let panel = SearchPanelRules.content(reading: reading, inputs: SearchPanelInputs(open: nil)) { _ in "" }
        let action = SearchPanelRules.action(of: try #require(panel.rows.first), reading: reading, now: Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian))
        let today = SearchSuggestionRules.content(
            text: Self.message, scoped: false, recents: [], photos: [], photosExpanded: false, matches: [], canMessage: { _ in true })

        // Assert
        #expect(panel.rows.first == .address(.openLink(link)))
        #expect(action == .openLink(link.link))
        #expect(today == .typing([.openLink(link), .query(Self.message)]))
    }

    /// A megabyte of text is no link wherever a link is read (the sheet's reading, both search panels' first row), even
    /// when it begins as a link to a message and the link parser itself would read it (an unknown query item is ignored),
    /// while a link of the longest length still reads. Fails if the length cap is missing at any of these readers, or if
    /// it refuses a link of the longest length.
    @Test func aMegabyteOfTextIsNoLinkAndOffersNoRow() throws {
        // Arrange
        let huge = Self.message + "&pad=" + String(repeating: "a", count: 1 << 20)
        let longest = Self.message + "&pad=" + String(repeating: "a", count: PastedLink.maximumLength - Self.message.utf8.count - 5)
        #expect(MatrixLink.parse(huge) != nil)
        #expect(longest.utf8.count == PastedLink.maximumLength)

        // Act
        let read = PastedLink(huge)
        let panel = SearchPanelRules.address(of: huge) { _ in true }
        let today = SearchSuggestionRules.address(of: huge) { _ in true }
        let readLongest = PastedLink(longest)

        // Assert
        #expect(read == nil)
        #expect(panel == nil)
        #expect(today == nil)
        #expect(readLongest != nil && readLongest?.link.target == PastedLink(Self.message)?.link.target)
    }
}
