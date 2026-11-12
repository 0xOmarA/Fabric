import FabricTestHarness
import Testing

/// AA-G4 `annotationsTellTheTruth` (agent access 17.5): the body `scripts/generate-tool-case-index.sh` runs in
/// `Generic/Generated/AnnotationsGeneric/`, one suite per scenario file whose test takes that file's cases in both
/// eras, on the fixture host: a tool the listing calls read-only sends no state-changing request and leaves no agent
/// operation; a command's first call, its steps allowed through the app's writer, acts once as the case's probe sees
/// it; and a tool the listing calls idempotent, called again with the same arguments, sends nothing and changes
/// nothing. A new scenario file adds its cases here with no edit.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum AnnotationsGeneric {
    /// The case's call does what its listed hints say.
    static func annotationsTellTheTruth(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await GenericWorlds.with(toolCase, test: test, file: file) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, era: era)

            // Act
            let findings = try await kit.annotationFindings(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [])
            return findings.isEmpty
        }
    }
}
