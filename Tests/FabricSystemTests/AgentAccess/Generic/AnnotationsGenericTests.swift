import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G4 `annotationsTellTheTruth` (agent access 17.5) over every case the scenario files register (`ToolCaseIndex`),
/// in both eras, on the fixture host: a tool the listing calls read-only sends no state-changing request and leaves no
/// agent operation; a command's first call, its steps allowed through the app's writer, acts once as the case's probe
/// sees it; and a tool the listing calls idempotent, called again with the same arguments, sends nothing and changes
/// nothing. A new scenario file adds its cases here with no edit.
@Suite(.scratchDirectory, .serialized)
struct AnnotationsGenericTests {
    /// The case's call does what its listed hints say.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    func annotationsTellTheTruth(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, era: era)

            // Act
            let findings = try await kit.annotationFindings(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [])
        }
    }
}
