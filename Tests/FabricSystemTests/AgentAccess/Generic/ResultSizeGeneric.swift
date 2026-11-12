import FabricTestHarness
import Testing

/// AA-G15 `resultsStayUnderTheBudget` (agent access 7.1, 17.5): the body `scripts/generate-tool-case-index.sh` runs in
/// `Generic/Generated/ResultSizeGeneric/`, one suite per scenario file whose test takes that file's cases in both eras,
/// on the fixture host. The world holds the long-message room (`WorldPart.longMessageRoom`, seeded for these cases
/// only), the case's plain-room role is bound to it and a `limit` the tool takes is at its largest up to the room's long
/// messages; each text block of the answer stays under 48,000 characters, the tool shrinks its answer rather than
/// refusing it as `result_too_large`, and an answer read from the long-message room carries every cursor its output
/// declares, so the rest can still be read. A new scenario file adds its cases here with no edit.
/// `ResultSizeGenericTests` runs the account-wide tools over `LargeAccount`.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum ResultSizeGeneric {
    /// The case's answer over the long-message room stays under the result budget and keeps its cursors.
    static func resultsStayUnderTheBudget(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await GenericWorlds.with(toolCase, world: [.longMessageRoom], test: test, file: file) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, era: era)

            // Act
            let findings = try await kit.resultSizeFindings(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [])
            return findings.isEmpty
        }
    }
}
