import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-I4 `pagingCoversEveryItemOnce` (agent access 7.1, 18), which keeps its interop number but runs here, on alice's
/// approved client over the fixture catalog: a multi-page `tools/list` and `fixture_numbers`, each read a page at a time
/// across an agent restart, list every item once and in order, the cursors the first agent gave paging on in the
/// second.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessPagingTests {
    /// The first page of `tools/list` and of nine numbers is read before the restart; after it, the same client's next
    /// connection follows both cursors to the end: the tools come out as the whole listing once, and the numbers as 10
    /// to 18 once.
    @Test func pagingCoversEveryItemOnce() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let sequence: JSONObject = ["from": 10, "count": 9]
            let firstTools = try await client.toolsPage(cursor: nil)
            let firstNumbers = try await client.callTool("fixture_numbers", arguments: sequence).member("structured")
            try await client.disconnect()
            await client.stop()

            // Act
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            var tools = firstTools.tools
            var toolCursor = firstTools.nextCursor
            while let cursor = toolCursor, tools.count <= 200 {
                let page = try await again.toolsPage(cursor: cursor)
                tools += page.tools
                toolCursor = page.nextCursor
            }
            var numbers = try firstNumbers.member("numbers").elements().map { try $0.decode(Int64.self, at: "value") }
            var numberCursor = try? firstNumbers.decode(String.self, at: "next_cursor")
            while let cursor = numberCursor, numbers.count <= 9 {
                var arguments = sequence
                arguments["cursor"] = .string(cursor)
                let page = try await again.callTool("fixture_numbers", arguments: arguments).member("structured")
                numbers += try page.member("numbers").elements().map { try $0.decode(Int64.self, at: "value") }
                numberCursor = try? page.decode(String.self, at: "next_cursor")
            }
            let listing = try await again.listTools()
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(firstTools.nextCursor != nil)
            #expect(tools == listing)
            #expect(numbers == Array(10...18))
        }
    }
}
