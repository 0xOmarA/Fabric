import FabricTestHarness
import Testing

/// AA-G23 `operationStatusMatchesTheIntent` (agent access 6.3, 17.5): the body `scripts/generate-tool-case-index.sh`
/// runs in `Generic/Generated/OperationStatusGeneric/`, one suite per scenario file whose tests take that file's cases in
/// both eras, on the fixture host, crossed with `MCPOwner` by one body function per owner. A case whose tool submits a
/// command runs it as `annotationsTellTheTruth` does, every step it posts allowed through the app's writer, and at each
/// change of the intent the rig's settles show (after the call, after each allowed step once the owner consumed its
/// news) the process that does not own alice's account reads every command the case made through `OperationStatusReader`
/// (the host's `agentCommands` probe) and gives what the owner committed: the owner's own reading over the same commits,
/// a status the intent row or the kept end allows, the shared failure reason the intent committed, and a success of
/// the command's kind naming what the server holds. Every registered kind a catalog tool or fixture prepares is driven,
/// with every value of it a `ToolCase` reaches (`fixture_moderate`'s four moderation values of `sync.membership`). A
/// tool that only reads or waits prepares no kind, so its case checks that from the catalog and builds no world. A new
/// scenario file adds its cases here with no edit.
///
/// The functions take `toolCase` and `era` first and become generated tests of each suite; `test` and `file` default to
/// the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`, scratch scope
/// (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side by side without
/// `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum OperationStatusGeneric {
    /// The case's operations, while the app owns alice's account, read by the agent host.
    static func operationStatusMatchesTheIntentWhileTheAppOwns(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try await matches(toolCase: toolCase, era: era, owner: .app, test: test, file: file)
    }

    /// The case's operations, while the agent host owns alice's account, read by an agent host that stands by.
    static func operationStatusMatchesTheIntentWhileTheAgentOwns(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try await matches(toolCase: toolCase, era: era, owner: .agent, test: test, file: file)
    }

    /// The body function of `owner`'s generated test, so a new owner fails to compile until it has one.
    static func bodyFunction(of owner: MCPOwner) -> String {
        switch owner {
        case .app: "operationStatusMatchesTheIntentWhileTheAppOwns"
        case .agent: "operationStatusMatchesTheIntentWhileTheAgentOwns"
        }
    }

    /// AA-G23 for one case, era and owner.
    private static func matches(toolCase: ToolCase, era: MCPClientEra, owner: MCPOwner, test: String, file: String) async throws {
        try GenericCaseSlots.required()
        guard try OperationStatusCases.submitsACommand(toolCase.tool) else {
            return
        }
        try await GenericWorlds.with(toolCase, owner: owner, test: test, file: file) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, era: era)

            // Act
            let run = try await kit.operationStatusRun(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(run.findings == [])
            #expect(kit.owner == owner)
            return run.findings.isEmpty && kit.owner == owner
        }
    }
}
