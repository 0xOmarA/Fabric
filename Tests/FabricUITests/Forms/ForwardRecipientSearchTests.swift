import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// Forward…'s search lists every recipient for no text, and for a typed text those whose name starts with it, then
/// those with a word that starts with it, then those holding it anywhere, ignoring case and accents.
struct ForwardRecipientSearchTests {
    /// A room recipient named `name`.
    static func room(_ name: String) throws -> ForwardRecipient {
        ForwardRecipient(room: try RoomId("!\(name.filter(\.isLetter)):example.org"), name: name, face: .room(.open))
    }

    @Test func emptyTextListsEveryRecipientInOrder() throws {
        // Arrange
        let recipients = try ["design", "all-hands", "Zoë"].map(Self.room)

        // Act
        let found = ForwardRecipientSearch.matching("  ", in: recipients)

        // Assert
        #expect(found == recipients)
    }

    @Test func namesStartingWithTheTextComeBeforeWordsThenAnywhere() throws {
        // Arrange
        let recipients = try ["team-design", "redesign", "Design reviews", "design-reference", "general"].map(Self.room)

        // Act
        let found = ForwardRecipientSearch.matching("DES", in: recipients).map(\.name)

        // Assert
        #expect(found == ["Design reviews", "design-reference", "team-design", "redesign"])
    }

    @Test func accentsAndCaseAreIgnored() throws {
        // Arrange
        let recipients = try ["Zoë Park", "Renée", "Bob"].map(Self.room)

        // Act
        let zoe = ForwardRecipientSearch.matching("zoe", in: recipients).map(\.name)
        let renee = ForwardRecipientSearch.matching("RENEE", in: recipients).map(\.name)
        let none = ForwardRecipientSearch.matching("xyz", in: recipients)

        // Assert
        #expect(zoe == ["Zoë Park"])
        #expect(renee == ["Renée"])
        #expect(none.isEmpty)
    }
}
