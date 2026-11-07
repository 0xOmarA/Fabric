import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_numbers` (agent access 7, 7.1) through the production composition serving the fixture catalog and the
/// shipped relay: a sequence paged with the framework's sealed cursors lists every number once, in order, and the last
/// page carries no cursor; a cursor the client altered or another client's is `cursor_invalid` and lists nothing; a
/// cursor survives an agent restart; a page the result budget stops early ends at the last number that fits; and
/// `tools/list` itself pages at the fixture host's 8 tools.
@Suite(.scratchDirectory, .serialized)
struct FixtureNumbersToolTests {
    /// Nine numbers at the default page size of four come back as pages of four, four and one, each page's cursor
    /// leading to the next and the last page with none; a tampered cursor is refused.
    @Test func pagesListEveryNumberOnceAndATamperedCursorIsRefused() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let sequence: JSONObject = ["from": 10, "count": 9]

            // Act
            var pages: [[Int64]] = []
            var cursors: [String] = []
            var arguments = sequence
            while pages.count < 4 {
                let page = try await client.callTool("fixture_numbers", arguments: arguments).member("structured")
                pages.append(try page.member("numbers").elements().map { number in try number.decode(Int64.self, at: "value") })
                guard let cursor = try? page.decode(String.self, at: "next_cursor") else {
                    break
                }
                cursors.append(cursor)
                arguments["cursor"] = .string(cursor)
            }
            var tamperedArguments = sequence
            tamperedArguments["cursor"] = .string(Self.altered(cursors.first ?? ""))
            let tampered = ToolCallAnswer(try await client.callTool("fixture_numbers", arguments: tamperedArguments))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(pages == [[10, 11, 12, 13], [14, 15, 16, 17], [18]])
            #expect(cursors.count == 2)
            #expect(tampered == ToolCallAnswer(isError: true, leadingCode: "cursor_invalid"))
        }
    }

    /// A cursor the agent sealed before it restarted pages on after it: the keys come from the account's sealing key,
    /// not from the process (4.8).
    @Test func cursorSurvivesAnAgentRestart() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let sequence: JSONObject = ["from": 10, "count": 9]
            let first = try await client.callTool("fixture_numbers", arguments: sequence).member("structured")
            let cursor = try first.decode(String.self, at: "next_cursor")
            try await client.disconnect()
            await client.stop()

            // Act
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            var arguments = sequence
            arguments["cursor"] = .string(cursor)
            let second = try await again.callTool("fixture_numbers", arguments: arguments).member("structured")
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(try second.member("numbers").elements().map { try $0.decode(Int64.self, at: "value") } == [14, 15, 16, 17])
        }
    }

    /// A cursor given to one client is `cursor_invalid` for another client approved on the same account with the same
    /// arguments: the seal binds the client.
    @Test func anotherClientsCursorIsRefused() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let owner = try await kit.client(.read)
            let sequence: JSONObject = ["from": 10, "count": 9]
            let cursor = try await owner.callTool("fixture_numbers", arguments: sequence).member("structured").decode(String.self, at: "next_cursor")
            try await owner.disconnect()
            await owner.stop()
            let other = try await kit.client(.read)
            var arguments = sequence
            arguments["cursor"] = .string(cursor)

            // Act
            let answer = ToolCallAnswer(try await other.callTool("fixture_numbers", arguments: arguments))
            try await other.disconnect()
            await other.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "cursor_invalid"))
        }
    }

    /// Ten numbers each repeated 5,000 times (about 10,000 characters each) at a limit of ten pass the 48,000-character
    /// result budget, so the page stops at the fourth number, the last that fits, and its cursor starts the next page at
    /// the fifth (7.1).
    @Test func pageTheBudgetStopsEndsAtTheLastNumberThatFits() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let wide: JSONObject = ["from": 0, "count": 10, "repeats": 5_000, "limit": 10]

            // Act
            let first = try await client.callTool("fixture_numbers", arguments: wide).member("structured")
            var next = wide
            next["cursor"] = .string(try first.decode(String.self, at: "next_cursor"))
            let second = try await client.callTool("fixture_numbers", arguments: next).member("structured")
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try first.member("numbers").elements().map { try $0.decode(Int64.self, at: "value") } == [0, 1, 2, 3])
            #expect(try second.member("numbers").elements().map { try $0.decode(Int64.self, at: "value") } == [4, 5, 6, 7])
        }
    }

    /// `tools/list` pages at the fixture host's size (7.1): a Read and Send client's listing of more than 8 tools comes
    /// in pages of 8 with a `nextCursor`, the last page holding the rest and none.
    @Test func toolsListItselfPagesAtEight() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let listing = try await client.listing()
            try await client.disconnect()
            await client.stop()

            // Assert
            let pages = try listing.decode([String].self, at: "raw").map { line in try ListedPage(line: line) }
            let total = try listing.decode([String].self, at: "tools").count
            #expect(total > 8)
            #expect(pages.map(\.tools) == Array(repeating: 8, count: total / 8) + (total % 8 == 0 ? [] : [total % 8]))
            #expect(pages.map(\.hasCursor) == Array(repeating: true, count: pages.count - 1) + [false])
        }
    }

    /// `cursor` with its last character changed, so its seal no longer verifies.
    private static func altered(_ cursor: String) -> String {
        let last = cursor.last == "A" ? "B" : "A"
        return String(cursor.dropLast()) + last
    }
}

/// One `tools/list` response line as the server wrote it: how many tools it lists and whether it carries a
/// `nextCursor`.
struct ListedPage: Sendable, Equatable {
    /// The tools on the page.
    let tools: Int
    /// Whether a next page follows.
    let hasCursor: Bool

    /// The page of the raw response `line`.
    init(line: String) throws {
        let result = try JSONDocument.parse(Array(line.utf8)).root.member("result")
        tools = try result.member("tools").elements().count
        hasCursor = (try? result.decode(String.self, at: "nextCursor")) != nil
    }
}

/// What the generic tests need to call `fixture_numbers` (agent access 17.4): a short sequence, and the default oracle
/// (no state-changing request), which a read of its own arguments must show.
extension FixtureNumbersToolTests: ToolCaseProvider {
    /// A sequence of three numbers.
    static let toolCase = ToolCase("fixture_numbers", arguments: ["from": .literal(0), "count": .literal(3)])
}
