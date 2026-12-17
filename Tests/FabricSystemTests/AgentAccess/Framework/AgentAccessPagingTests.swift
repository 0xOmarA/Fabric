import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

@Suite(.scratchDirectory)
struct AgentAccessPagingTests {
    /// A cursor issued before a restart must still resume the approved client's actual room list.
    @Test func pagingCoversEveryItemOnce() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.read)
            let expected = try await client.callTool("list_conversations", arguments: [:]).member("structured")
                .member("conversations").elements().map { try $0.decode(String.self, at: "id") }
            var page = try await client.callTool("list_conversations", arguments: ["limit": 1]).member("structured")
            try await client.disconnect()
            await client.stop()
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            var rooms: [String] = []
            for index in expected.indices {
                let rows = try page.member("conversations").elements()
                #expect(rows.count == 1)
                let row = try #require(rows.first)
                rooms.append(try row.decode(String.self, at: "id"))
                guard index + 1 < expected.count else { break }
                let cursor = try page.decode(String.self, at: "next_cursor")
                page = try await again.callTool("list_conversations", arguments: ["limit": 1, "cursor": .string(cursor)]).member("structured")
            }
            try await again.disconnect()
            await again.stop()
            #expect(expected.count > 1)
            #expect(rooms == expected)
            #expect((try? page.decode(String.self, at: "next_cursor")) == nil)
        }
    }
}
