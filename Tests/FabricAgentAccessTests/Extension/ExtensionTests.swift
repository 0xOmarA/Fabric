import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// AA-T21 (agent access 6.0, 19.1): a tool over a test-only kind and read model, declared only in this folder,
/// registers in a catalog, is listed, plans, submits and has its outcome rebuilt by `get_operation`, with no framework
/// file touched.
@Suite(.scratchDirectory)
struct ExtensionTests {
    /// The extension's tool is listed, its call submits the extension's kind in the gated room, and `get_operation`
    /// rebuilds its outcome from the kind's own success type.
    @Test func aNewToolNeedsNoFrameworkEdit() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try AccessCatalog.production().adding(try AccessCatalog { ExtensionProbeTool.self })
        let server = world.server(catalog, standings: ["approved": AccessWorld.sender], facts: try AccessWorld.joinedFacts())
        let call = try AccessWorld.call("extension_probe", #"{"conversation":"!design:example.org","wait_seconds":0}"#)

        // Act
        let listed = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil)).tools.map(\.name)
        let started = await server.callTool(call, for: AccessWorld.peer())
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ExtensionProbeCommand.kind, success: ExtensionProbeCommand.Success(room: AccessWorld.room))))
        let handle = try #require(started.handle)
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        await world.finish()

        // Assert
        #expect(listed.last == "extension_probe")
        #expect(Set(listed.dropLast()).isSubset(of: Set(try AccessCatalog.production().descriptors.map(\.name.rawValue))))
        #expect(listed.contains("get_operation") && listed.contains("cancel_operation"))
        #expect(world.alice.submitted.map(\.kind) == [ExtensionProbeCommand.kind])
        #expect(read.value(at: "outcome") == ["room": "!design:example.org"])
    }
}
