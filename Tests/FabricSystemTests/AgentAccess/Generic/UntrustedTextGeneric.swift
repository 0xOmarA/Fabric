import FabricTestHarness
import Testing

/// AA-G17 `untrustedTextStaysInDataFields` (agent access 4.9, 17.5): the body `scripts/generate-tool-case-index.sh` runs
/// in `Generic/Generated/UntrustedTextGeneric/`, one suite per scenario file whose test takes that file's cases in both
/// eras, on the fixture host. Before the owner first syncs, nio's bob plants marker texts in a message, a file's name,
/// his display name, the plain room's name and topic and an invitation's reason, and publishes a room in the directory
/// whose name, topic and alias are markers; alice's own display name and her scratch rooms' names are markers too
/// (`WorldPart.untrustedMarkers`). Every text the case's setup writes (its `SetupValue`s: `read_messages`' newest
/// messages, `wait_for_events`' message, `respond_to_invite`'s invitation reason, `fixture_whoami`'s display name)
/// carries a marker too, and the case binds through its client, so `wait_for_events` waits after a cursor taken before
/// its setup's message: what the case's tool reads holds a marker. The case is then called once, and every line the
/// server wrote to the client (the listing, the server's instructions, the resources, notifications, the result), every
/// agent-access notice and every new step's Fabric line holds a marker only inside an `UntrustedText` field or a
/// labelled identifier field (`UntrustedTextOracle`); and a case whose output lists an `UntrustedText` field met a
/// marker in one, so no case passes by reading nothing a person wrote. A new scenario file adds its cases here with no
/// edit. The hostile
/// identifiers of 4.9 and the server faces are `UntrustedTextGenericTests`' legs, and its seeded fault proves this
/// oracle catches untrusted text in an error.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report.
/// Each call leases a started world of `GenericWorlds` that never ran its case, alone while it holds one of the generic
/// cases' slots (the generated suite's `.genericCaseSlot`, its reason at `GenericCaseSlots`), so the generated suites
/// run side by side without `.serialized`.
enum UntrustedTextGeneric {
    /// The case's call leaves the markers only in data fields.
    static func untrustedTextStaysInDataFields(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await GenericWorlds.with(toolCase, world: [.untrustedMarkers], test: test, file: file) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, era: era, asks: .nothing)

            // Act
            let reading = try await kit.untrustedTextReading(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(reading.findings == [])
            #expect(!reading.readNoMarker, "the answer lists untrusted text, yet no marker reached it")
            // A command may overwrite the world's marked state (`set_display_name` replaces alice's marked name), which
            // a later case's read must still find, so its world is retired rather than leased again.
            let changesState = try OperationStatusCases.submitsACommand(toolCase.tool)
            return reading.findings.isEmpty && !reading.readNoMarker && !changesState
        }
    }
}
