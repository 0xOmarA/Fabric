import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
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

/// What the generic tests need to call `search_people` (agent access 17.4): a search term, which no world role gives.
extension SearchPeopleToolTests: ToolCaseProvider {
    /// A search for bob's name.
    static let toolCase = ToolCase("search_people", arguments: ["query": .literal("bob")])
}
