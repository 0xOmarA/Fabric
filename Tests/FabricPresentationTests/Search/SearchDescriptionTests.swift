import FabricCore
import FabricPresentation
import Testing

@MainActor
struct SearchDescriptionTests {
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
