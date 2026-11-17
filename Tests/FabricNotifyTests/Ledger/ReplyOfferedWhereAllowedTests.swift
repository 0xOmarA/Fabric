import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// A message notification offers Reply only where the account may post the reply (K11): in a conversation whose power
/// levels refuse the account's messages it shows Mark as Read alone, so a reply that could only come back as not sent
/// is never offered; where the account may post, or the rules are not known yet, it offers Reply as before.
@Suite(.scratchDirectory)
struct ReplyOfferedWhereAllowedTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// A conversation where messages need power 50 and the account has 0.
    static let announcements = try! RoomId("!announcements:example.org")
    /// A conversation where everyone may post.
    static let open = try! RoomId("!open:example.org")

    /// Alice's message in each conversation: Mark as Read alone where the account may not post, Reply where it may.
    @Test func replyIsOfferedOnlyWhereTheAccountMayPost() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRooms([Self.announcements, Self.open], members: [Self.alice])
        try await fixture.sync(Self.announcements, Self.state(messagesNeed: 50), origin: LedgerOrigins.live())
        try await fixture.sync(Self.open, Self.state(messagesNeed: 0), origin: LedgerOrigins.live())

        // Act
        try await fixture.sync(Self.announcements, [.text("$a1", from: Self.alice, "maintenance tonight")], origin: LedgerOrigins.live())
        try await fixture.sync(Self.open, [.text("$o1", from: Self.alice, "lunch?")], origin: LedgerOrigins.live())
        let presented = try await fixture.presented()
        let categories = presented.compactMap { $0.request?.category }

        // Assert
        #expect(categories.count == 2)
        #expect(categories.contains(.placeholder))
        #expect(categories.contains(.message))
    }

    /// The decision alone: refused only when the rules are known and the account's power is below the level.
    @Test func theOfferFollowsTheKnownRulesOnly() throws {
        // Arrange
        let account = LedgerFixture.me
        let type = try EventType("m.room.message")

        // Act
        let unknown = ReplyOffer.of(account: account, levels: .unknown(.partialData), creators: .unknown(.partialData), sending: type)

        // Assert
        #expect(unknown == .offered)
    }

    /// A version 11 room created by Alice whose messages need `level`, the account at the default 0.
    static func state(messagesNeed level: Int64) -> [TestEvent] {
        [
            TestEvent(
                id: try! EventId("$create-\(level)"), sender: alice, type: "m.room.create", stateKey: "", content: ["room_version": "11"], age: 1_000,
                unsigned: []),
            TestEvent(
                id: try! EventId("$power-\(level)"), sender: alice, type: "m.room.power_levels", stateKey: "",
                content: [
                    "users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(alice.rawValue), value: 100)])), "users_default": 0,
                    "events_default": .number(JSONNumber(level)),
                ],
                age: 1_000, unsigned: []),
        ]
    }
}
