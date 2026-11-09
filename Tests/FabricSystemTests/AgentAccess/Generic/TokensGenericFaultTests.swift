import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G18's oracle on its seeded fault (agent access 4.8, 17.5): with the agent host's `--seeded-fault leaked-token`,
/// `fixture_numbers`' page cursor is plain text bound to no client, and the oracle `TokensGeneric` runs for every case
/// finds exactly that for the fixture's own case, so `tokensAreBoundToTheirClient` is shown to catch a token another
/// client can use.
@Suite(.scratchDirectory, .genericCaseSlot)
struct TokensGenericFaultTests {
    /// Another approved client reads the next page with the first client's cursor; a changed cursor is still refused
    /// and the cursor still works for its own client.
    @Test func leakedTokenIsFound() async throws {
        // Arrange
        let toolCase = FixtureNumbersToolTests.toolCase

        // Act
        let findings = try await TokensGeneric.tokenFindings(
            of: toolCase, era: .modern, catalog: .withFixturesSeeding(.leakedToken), test: #function, file: #fileID)

        // Assert
        #expect(findings == [.otherClientUsed("/structured/next_cursor", "data")])
    }
}
