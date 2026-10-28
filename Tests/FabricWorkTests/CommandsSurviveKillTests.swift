import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Commands survive the death of the process that submitted them (BB-A11 unit variant with two OS processes
/// on one root and the fake server; the full variant with FabricHost processes, tuwunel and nio is W10.3's).
@Suite(.serialized, .scratchDirectory)
struct CommandsSurviveKillTests {
    /// The app process submits three sends while the agent process owns the account with no importer running,
    /// and is killed with SIGKILL before any import; the agent then imports them and every one is delivered
    /// once, in order, with its original transaction ID.
    @Test(.enabled(if: WorkChildScenario.current == nil))
    func commandsSurviveKillBeforeImport() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        try await fixture.markInitialized()
        let harness = try EngineHarness(owner: try await fixture.owner(role: .agent), server: server)
        let child = try WorkChild.start(.submitThreeSends, root: fixture.rootURL)
        let transactionIds = try await child.marker(WorkChild.submittedMarker).split(separator: "\n").map(String.init)
        child.kill()
        let inboxBeforeImport = try await readableRows(try await fixture.inbox(role: .agent)).count
        let intentsBeforeImport = try await harness.owner.allIntents()
        let importer = CommandImporter(
            inbox: try await fixture.inbox(role: .agent), writer: harness.owner.writer,
            handlers: try TestRegistry.handlers(kinds: harness.kinds), time: .system)

        // Act
        let report = try await importer.importPending()
        let running = harness.startEngine()
        try await eventually("three sends delivered") { await server.timeline.count == 3 }
        await running.stop()

        // Assert
        #expect(child.process.terminationReason == .uncaughtSignal)
        #expect(inboxBeforeImport == 3)
        #expect(intentsBeforeImport.isEmpty)
        #expect(report.imported.count == 3)
        #expect(await server.timeline == WorkChildScenario.bodies)
        #expect(await server.requests(of: .send).map(\.key) == transactionIds)
    }
}
