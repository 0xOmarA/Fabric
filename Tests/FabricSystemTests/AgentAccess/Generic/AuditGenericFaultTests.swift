import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G7's oracle on its seeded fault (agent access 11, 17.5): with the agent host's `--seeded-fault missing-audit-row`,
/// a call that succeeded leaves no row in `agent.sqlite`, and the oracle `AuditGeneric` runs for every case finds
/// exactly that for `fixture_numbers`' case, so `everyCallIsAudited` is shown to catch a missing audit row.
@Suite(.scratchDirectory, .genericCaseSlot)
struct AuditGenericFaultTests {
    /// The two reads' aggregated row is missing; the failure's and the refusals' rows are there.
    @Test func missingAuditRowIsFound() async throws {
        // Arrange
        let toolCase = FixtureNumbersToolTests.toolCase

        // Act
        let findings = try await AuditGeneric.auditFindings(
            of: toolCase, era: .modern, catalog: .withFixturesSeeding(.missingAuditRow), test: #function, file: #fileID)

        // Assert
        #expect(
            findings == [
                .missing(ExpectedActivity(leg: .success, client: .caller, tool: "fixture_numbers", account: .alice, outcome: "counted", count: 2))
            ])
    }
}
