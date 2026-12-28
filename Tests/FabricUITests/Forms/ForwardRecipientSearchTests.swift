import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// Forward…'s search lists every recipient for no text, and for a typed text those whose name starts with it, then
/// those with a word that starts with it, then those holding it anywhere, ignoring case and accents.
struct ForwardRecipientSearchTests {
    static func room(_ name: String) throws -> ForwardRecipient {
        ForwardRecipient(room: try RoomId("!\(name.filter(\.isLetter)):example.org"), name: name, face: .room(.open))
    }

    @Test func emptyTextListsEveryRecipientInOrder() throws {
        let recipients = try ["design", "all-hands", "Zoë"].map(Self.room)

        let found = ForwardRecipientSearch.matching("  ", in: recipients)

        #expect(found == recipients)
    }

    @Test func aHandleFindsOnlyTheIntendedPersonEvenOutsideTheSidebar() throws {
        let one = ForwardRecipient(room: try RoomId("!one:example.org"), name: "Sam Rivera", face: .person(try UserId("@sam:example.org"), photo: nil))
        let two = ForwardRecipient(room: try RoomId("!two:example.org"), name: "Sam Rivera", face: .person(try UserId("@samir:example.org"), photo: nil))
        let choices = [one, two, try Self.room("Sam Rivera")]
        #expect(ForwardRecipientSearch.matching("@sam:example.org", in: choices) == [one])
        #expect(ForwardRecipientSearch.matching("samir", in: choices) == [two])
        #expect(ForwardRecipientSearch.matching("Sam Rivera", in: choices) == choices)
    }

    @Test func aPublishedAddressFindsTheRoomAndExplainsTheMatch() throws {
        let main = try RoomAlias("#evening-press:example.org")
        let alternate = try RoomAlias("#night-desk:example.org")
        let editions = ForwardRecipient(
            room: try RoomId("!editions:example.org"), name: "Late editions", face: .room(.closed), addresses: [main, alternate])
        let choices = [try Self.room("#night-desk:example.org archive"), editions]
        let exact = ForwardRecipientSearch.matching(alternate.rawValue, in: choices)
        #expect(exact.first?.room == editions.room)
        #expect(exact.first?.identity?.full == alternate.rawValue)
        #expect(ForwardRecipientSearch.matching("evening", in: choices).first?.identity?.full == main.rawValue)
        #expect(ForwardRecipientSearch.matching("evening-press:example.org", in: choices).map(\.room) == [editions.room])
        #expect(ForwardRecipientSearch.matching("example", in: [editions]).isEmpty)
        #expect(ForwardRecipientSearch.matching("Late editions", in: choices) == [editions])
    }

    @Test func namesStartingWithTheTextComeBeforeWordsThenAnywhere() throws {
        let recipients = try ["team-design", "redesign", "Design reviews", "design-reference", "general"].map(Self.room)

        let found = ForwardRecipientSearch.matching("DES", in: recipients).map(\.name)

        #expect(found == ["Design reviews", "design-reference", "team-design", "redesign"])
    }

    @Test func accentsAndCaseAreIgnored() throws {
        let recipients = try ["Zoë Park", "Renée", "Bob"].map(Self.room)

        let zoe = ForwardRecipientSearch.matching("zoe", in: recipients).map(\.name)
        let renee = ForwardRecipientSearch.matching("RENEE", in: recipients).map(\.name)
        let none = ForwardRecipientSearch.matching("xyz", in: recipients)

        #expect(zoe == ["Zoë Park"])
        #expect(renee == ["Renée"])
        #expect(none.isEmpty)
    }
}
