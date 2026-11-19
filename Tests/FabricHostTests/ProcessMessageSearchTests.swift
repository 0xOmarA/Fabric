import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// The production reads behind `search_messages` (agent access 15.17, 4.10) over a composed host's account store,
/// through `ProcessAccountSources.messageSearch(under:)`: the conversations a search covers split by the grant inside
/// the read, and the rule that a typed user ID names a person only when a conversation the grant shows holds them.
@Suite(.scratchDirectory)
struct ProcessMessageSearchTests {
    /// The joined room without encryption, named "Lobby".
    private static let plain = try! RoomId("!plain:fabric.test")
    /// The joined encrypted room.
    private static let secret = try! RoomId("!secret:fabric.test")

    /// A `/sync` in which Bob joins `!plain` and Carol joins `!secret`.
    private static var bobAndCarolJoin: JSONValue {
        let join = { (user: String, id: String) -> JSONValue in
            [
                "type": "m.room.member", "state_key": .string(user), "sender": .string(user), "event_id": .string(id),
                "origin_server_ts": 1_793_005_270_000, "content": ["membership": "join"],
            ]
        }
        return [
            "next_batch": "s2",
            "rooms": [
                "join": [
                    "!plain:fabric.test": ["timeline": ["events": [join("@bob:fabric.test", "$bob-joins-plain")], "limited": false]],
                    "!secret:fabric.test": ["timeline": ["events": [join("@carol:fabric.test", "$carol-joins-secret")], "limited": false]],
                ]
            ],
        ]
    }

    /// The grant's filter is applied in the read: under a grant without encrypted conversations the encrypted room is
    /// only counted as hidden and the plain one is shown with its name and as unencrypted; under one with every room
    /// both are shown and the encrypted one says so; invitations are neither. Mistake it catches: the conversations
    /// read without the grant's rule, or invitations counted as searched conversations.
    @Test func conversationsAreSplitByTheGrantInsideTheRead() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "search-conversations")
        let unencrypted = try world.grant(rooms: .unencryptedOnly)
        let every = try world.grant(rooms: .everyRoom)

        // Act
        let filtered = try await world.sources.messageSearch(under: unencrypted).conversations(rooms: .unencryptedOnly)
        let all = try await world.sources.messageSearch(under: every).conversations(rooms: .everyRoom)
        await world.stop()

        // Assert
        #expect(Set(filtered.shown.keys) == [Self.plain])
        #expect(filtered.hidden == [Self.secret])
        #expect(filtered.shown[Self.plain]?.name == UserText("Lobby"))
        #expect(filtered.shown[Self.plain]?.encrypted == false)
        #expect(Set(all.shown.keys) == [Self.plain, Self.secret])
        #expect(all.hidden.isEmpty)
        #expect(all.shown[Self.secret]?.encrypted == true)
    }

    /// A conversation the account left is searched; one it was banned from is not, and is not counted either. Mistake
    /// it catches: the searched conversations read as the joined ones, or a ban read as leaving.
    @Test func leftConversationIsSearchedAndBannedOneIsNot() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "search-left")
        let every = try world.grant(rooms: .everyRoom)
        try await world.sync(SourcesWorld.plainLeftAndSecretBanned)

        // Act
        let conversations = try await world.sources.messageSearch(under: every).conversations(rooms: .everyRoom)
        await world.stop()

        // Assert
        #expect(Set(conversations.shown.keys) == [Self.plain])
        #expect(conversations.hidden.isEmpty)
    }

    /// Programs review row 8 in production: a typed user ID is a person when a conversation the grant shows holds them,
    /// and not found when only a hidden one does or none does, so a program cannot learn who is in a hidden
    /// conversation; under a grant with every room the encrypted room's member is found. Mistake it catches: the
    /// directory resolver's answer for a typed ID passed on, which names anyone.
    @Test func typedUserIDIsFoundOnlyInAConversationTheGrantShows() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "search-people")
        try await world.sync(Self.bobAndCarolJoin)
        let unencrypted = try await world.sources.messageSearch(under: try world.grant(rooms: .unencryptedOnly))
        let every = try await world.sources.messageSearch(under: try world.grant(rooms: .everyRoom))
        let limited = unencrypted.resolver(conversations: try await unencrypted.conversations(rooms: .unencryptedOnly))
        let full = every.resolver(conversations: try await every.conversations(rooms: .everyRoom))

        // Act
        let bob = await limited.resolve(person: .userID("@bob:fabric.test"))
        let carol = await limited.resolve(person: .userID("@carol:fabric.test"))
        let stranger = await limited.resolve(person: .userID("@stranger:other.test"))
        let carolInEvery = await full.resolve(person: .userID("@carol:fabric.test"))
        await world.stop()

        // Assert
        #expect(Self.isPerson(bob))
        #expect(carol == .notFound)
        #expect(stranger == .notFound)
        #expect(Self.isPerson(carolInEvery))
    }

    /// Whether `resolution` names one person.
    private static func isPerson(_ resolution: PersonResolution) -> Bool {
        if case .person = resolution { true } else { false }
    }
}
