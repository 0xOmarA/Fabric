import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_numbers` (agent access 7, 7.1) through the production composition serving the fixture catalog and the
/// shipped relay: a sequence paged with the framework's sealed cursors lists every number once, in order, and the last
/// page carries no cursor, while a cursor the client altered is `cursor_invalid` and lists nothing.
@Suite(.scratchDirectory, .serialized)
struct FixtureNumbersToolTests {
    /// Nine numbers at the default page size of four come back as pages of four, four and one, each page's cursor
    /// leading to the next and the last page with none; a tampered cursor is refused.
    @Test func pagesListEveryNumberOnceAndATamperedCursorIsRefused() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let approved = try await ApprovedAccessClient.start(on: rig, scope: "read", catalog: .withFixtures)
            let sequence: JSONObject = ["from": 10, "count": 9]

            // Act
            var pages: [[Int64]] = []
            var cursors: [String] = []
            var arguments = sequence
            while pages.count < 4 {
                let page = try await approved.client.callTool("fixture_numbers", arguments: arguments).member("structured")
                pages.append(try page.member("numbers").elements().map { number in try number.decode(Int64.self, at: "value") })
                guard let cursor = try? page.decode(String.self, at: "next_cursor") else {
                    break
                }
                cursors.append(cursor)
                arguments["cursor"] = .string(cursor)
            }
            var tamperedArguments = sequence
            tamperedArguments["cursor"] = .string(Self.altered(cursors.first ?? ""))
            let tampered = ToolCallAnswer(try await approved.client.callTool("fixture_numbers", arguments: tamperedArguments))
            try await approved.stop()

            // Assert
            #expect(pages == [[10, 11, 12, 13], [14, 15, 16, 17], [18]])
            #expect(cursors.count == 2)
            #expect(tampered == ToolCallAnswer(isError: true, leadingCode: "cursor_invalid"))
        }
    }

    /// `cursor` with its last character changed, so its seal no longer verifies.
    private static func altered(_ cursor: String) -> String {
        let last = cursor.last == "A" ? "B" : "A"
        return String(cursor.dropLast()) + last
    }
}

/// What the generic tests need to call `fixture_numbers` (agent access 17.4): a short sequence, and the default oracle
/// (no state-changing request), which a read of its own arguments must show.
extension FixtureNumbersToolTests: ToolCaseProvider {
    /// A sequence of three numbers.
    static let toolCase = ToolCase("fixture_numbers", arguments: ["from": .literal(0), "count": .literal(3)])
}
