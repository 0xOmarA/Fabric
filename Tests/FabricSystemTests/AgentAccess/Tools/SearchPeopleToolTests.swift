import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `search_people` (agent access 15.7) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: people search merges alice's own people with tuwunel's user directory and a typed ID's
/// profile, as the interface's people search does.
@Suite(.scratchDirectory, .serialized)
struct SearchPeopleToolTests {
    /// Bob, who shares rooms with alice, and carol are each found by their full ID; neither has a direct chat with
    /// alice, so neither result names one.
    @Test func searchPeopleFindsBobAndCarolByTheirIds() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.read)
            let bob = kit.world.bob.userID
            let carol = kit.world.carol.userID

            // Act
            let forBob = try await client.callTool("search_people", arguments: ["query": .string(bob.rawValue)])
            let forCarol = try await client.callTool("search_people", arguments: ["query": .string(carol.rawValue)])
            try await client.disconnect()
            await client.stop()

            // Assert
            let bobs = try forBob.member("structured").member("people").elements()
            let foundBob = try #require(bobs.first { (try? $0.decode(UserId.self, at: "person")) == bob })
            #expect(foundBob["direct_conversation"] == nil)
            let carols = try forCarol.member("structured").member("people").elements()
            let foundCarol = try #require(carols.first { (try? $0.decode(UserId.self, at: "person")) == carol })
            #expect(foundCarol["direct_conversation"] == nil)
        }
    }
}

extension SearchPeopleToolTests {
    /// Alice marks a scratch room she shares with bob alone as her direct chat with him, then turns encryption on in
    /// it: a client allowed encrypted conversations finds bob with that chat and lists it under `filter: direct`; a
    /// client without them finds bob with no chat and lists no direct chat, so the hidden chat reads exactly like none
    /// (agent access 4.10).
    @Test func searchPeopleNamesOnlyADirectChatTheGrantShows() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let alice = kit.world.alice.user
            let bob = kit.world.bob.userID
            let room = try kit.scratchRoom()
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/user/\(alice.userID.rawValue)/account_data/m.direct",
                        body: [JSONKey(bob.rawValue): [.string(room.rawValue)]]),
                    as: alice
                ).requiring(status: 200..<300, path: "account_data")
            }
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                    as: alice
                ).requiring(status: 200..<300, path: "state")
            }
            let included = try await kit.client(.read)
            let excluded = try await kit.client(.read, encrypted: .excluded)

            // Act
            var found: [JSONView] = []
            var listed: [[JSONView]] = []
            for client in [included, excluded] {
                let people = try await client.callTool("search_people", arguments: ["query": .string(bob.rawValue)]).member("structured").member("people")
                found.append(try #require(try people.elements().first { (try? $0.decode(UserId.self, at: "person")) == bob }))
                listed.append(try await client.callTool("list_conversations", arguments: ["filter": "direct"]).member("structured").member("conversations").elements())
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(try found[0].decode(RoomId.self, at: "direct_conversation") == room)
            #expect(found[1]["direct_conversation"] == nil)
            #expect(try listed[0].map { try $0.decode(RoomId.self, at: "id") } == [room])
            #expect(listed[1].isEmpty)
        }
    }
}

extension SearchPeopleToolTests {
    /// The grant governs what the store says about people (agent access 4.10, 15.7): dana shares only an encrypted
    /// room with alice, carol that room and the unencrypted separated room. A client allowed encrypted conversations
    /// finds dana as a `contact`; a client without them never gets dana as a `contact`, by name or by full ID: she comes
    /// back only as the server's `directory` answer or the typed ID's `exact_id`, with no direct chat; carol stays a
    /// `contact` through the room the client sees. Mistake caught: people search over every room whatever the grant
    /// (dana a `contact` through a hidden room).
    @Test func aPersonOnlyInAHiddenConversationIsNoContact() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let alice = kit.world.alice.user
            let carol = kit.world.carol
            let room = try kit.scratchRoom()
            let dana = try await kit.rig.tenant.registerUser(prefix: "dana")
            try await kit.atServer {
                for guest in [dana, carol] {
                    _ = try await kit.rig.tenant.request(
                        RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(guest.userID.rawValue)]),
                        as: alice
                    ).requiring(status: 200..<300, path: "invite")
                    _ = try await kit.rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: guest)
                        .requiring(status: 200..<300, path: "join")
                }
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                    as: alice
                ).requiring(status: 200..<300, path: "state")
            }
            let included = try await kit.client(.read)
            let excluded = try await kit.client(.read, encrypted: .excluded)
            let local = String(dana.userID.rawValue.dropFirst().prefix { $0 != ":" })

            // Act
            var found: [[JSONView]] = []
            for (client, query) in [(included, local), (excluded, local), (excluded, dana.userID.rawValue), (excluded, String(carol.userID.rawValue.dropFirst().prefix { $0 != ":" }))] {
                let people = try await client.callTool("search_people", arguments: ["query": .string(query)]).member("structured").member("people")
                found.append(try people.elements())
            }
            for client in [included, excluded] {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            let danaIn = { (people: [JSONView]) in people.first { (try? $0.decode(UserId.self, at: "person")) == dana.userID } }
            #expect(try danaIn(found[0])?.decode(String.self, at: "source") == "contact")
            for people in [found[1], found[2]] {
                if let person = danaIn(people) {
                    #expect(["directory", "exact_id"].contains(try person.decode(String.self, at: "source")))
                    #expect(person["direct_conversation"] == nil)
                }
            }
            #expect(danaIn(found[2]) != nil)
            let carolFound = try #require(found[3].first { (try? $0.decode(UserId.self, at: "person")) == carol.userID })
            #expect(try carolFound.decode(String.self, at: "source") == "contact")
        }
    }
}

/// `SharedPeople`' leak probe, half of its registration (agent access 4.10, 17.4): the people it keeps as contacts when
/// the leak world asks about each of its people, so a person kept through a hidden room would show as its member.
enum SharedPeopleProbe: LeakProbe, LeakProbeProvider {
    /// The probe is its own provider.
    typealias Probe = SharedPeopleProbe

    /// With no person to ask, it names nobody.
    static func observe(_ model: SharedPeople) async throws -> LeakObservation {
        try await observe(model, asking: .none)
    }

    /// The people it keeps among those asked.
    static func observe(_ model: SharedPeople, asking questions: LeakQuestions) async throws -> LeakObservation {
        LeakObservation(rooms: [], names: [], members: try await model.sharing(Array(questions.people)), counts: [:])
    }
}

/// What the generic tests need to call `search_people` (agent access 17.4): a search term, which no world role gives.
extension SearchPeopleToolTests: ToolCaseProvider {
    /// A search for bob's name.
    static let toolCase = ToolCase("search_people", arguments: ["query": .literal("bob")])
}
