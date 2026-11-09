import FabricTestHarness
import Testing

/// AA-G17 `untrustedTextStaysInDataFields` (agent access 4.9, 17.5): the body `scripts/generate-tool-case-index.sh` runs
/// in `Generic/Generated/UntrustedTextGeneric/`, one suite per scenario file whose test takes that file's cases in both
/// eras, on the fixture host. Before the owner first syncs, nio's bob plants marker texts in a message, a file's name,
/// his display name, the plain room's name and topic and an invitation's reason, and alice's scratch rooms are named
/// with markers (`WorldPart.untrustedMarkers`); the case is then called once, and every line the server wrote to the
/// client (the listing, the server's instructions, the resources, notifications, the result), every agent-access
/// notice and every new step's Fabric line holds a marker only inside an `UntrustedText` field or a labelled
/// identifier field (`UntrustedTextOracle`). A new scenario file adds its cases here with no edit. The hostile
/// identifiers of 4.9 and the server faces are `UntrustedTextGenericTests`' legs, and its seeded fault proves this
/// oracle catches untrusted text in an error.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum UntrustedTextGeneric {
    /// The case's call leaves the markers only in data fields.
    static func untrustedTextStaysInDataFields(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await MCPScenario.with(catalog: .withFixtures, world: [.untrustedMarkers], test: test, file: file) { kit in
            // Arrange
            let markers = try await kit.parts.untrustedMarkers()
            let client = try await kit.client(.readAndSend, era: era)

            // Act
            let findings = try await kit.untrustedTextFindings(of: toolCase, client: client, markers: markers.named)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [])
        }
    }
}
