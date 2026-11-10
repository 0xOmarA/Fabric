import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G2's oracle on its seeded fault (agent access 17.5): with the agent host's `--seeded-fault schema-mismatch`,
/// `fixture_device_preference` answers a `background_delivery` its listed enum does not hold, and the oracle
/// `SchemasGeneric` runs for every case finds exactly that for the fixture's own case, so `schemasAreValidAndHonoured`
/// is shown to catch a structured result that breaks its schema.
@Suite(.scratchDirectory, .genericCaseSlot)
struct SchemasGenericFaultTests {
    /// The SDK refuses the call's structured result as invalid against the listed output schema, and nothing else is
    /// found.
    @Test func schemaMismatchIsFound() async throws {
        // Arrange
        let toolCase = FixtureDevicePreferenceToolTests.toolCase

        // Act
        let findings = try await SchemasGeneric.schemaFindings(
            of: toolCase, era: .modern, catalog: .withFixturesSeeding(.schemaMismatch), test: #function, file: #fileID)

        // Assert
        #expect(findings.count == 1)
        #expect(
            findings.allSatisfy { finding in
                guard case .callRefusedBySDK(let message) = finding else {
                    return false
                }
                return message.contains("Invalid structured content") && message.contains("seeded_schema_mismatch")
            }, "\(findings)")
    }
}
