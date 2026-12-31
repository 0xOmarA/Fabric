import FabricCore
@testable import FabricPresentation
import Testing

@MainActor
struct SearchDescriptionTests {
    @Test func aDMNamesTheOtherParticipantOnceEvenWhenTheSenderHasTheSameName() throws {
        let peer = try UserId("@tess:example.org")
        let other = try UserId("@tessa:example.org")
        let room = SearchConversation(
            room: try RoomId("!station:example.org"), name: "Tess", mark: .person(peer),
            line: .members(2), membership: .joined, encrypted: true)
        let sender = SearchSender(user: peer, name: "Tess")
        #expect(room.context(inThread: false, sender: sender) == .direct(person: nil))
        #expect(room.context(inThread: false, sender: SearchSender(user: other, name: "Tess")) == .direct(person: "Tess"))
        #expect(room.context(inThread: false, sender: SearchSender(user: peer, name: "T")) == .direct(person: "Tess"))
        #expect(room.context(inThread: true, sender: sender) == .thread(roomName: "Tess", mark: .person(peer)))
    }

    /// A conversation the directory offered by its address shows the address that matched (DESIGN 3.6.2): "road" finds
    /// no word of "Q3 Planning" but the local part of `#roadmap:example.org`, so the row shows that address; "plan" finds
    /// the name, so no address shows; "example" begins only the server part, which never names a conversation, so none
    /// shows either. Mistakes caught: the address shown whatever the name shows, the server part taken as a match.
    @Test func aConversationOfferedByItsAddressShowsTheAddressThatMatched() throws {
        let conversation = SearchConversation(
            room: try RoomId("!q3:example.org"), name: "Q3 Planning", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false,
            addresses: ["#roadmap:example.org", "#q3-plan:example.org"])

        let byAddress = conversation.matchedAddress(for: "road")
        let byName = conversation.matchedAddress(for: "plan")
        let byServer = conversation.matchedAddress(for: "example")

        #expect(byAddress == "#roadmap:example.org")
        #expect(byName == nil)
        #expect(byServer == nil)
    }
}
