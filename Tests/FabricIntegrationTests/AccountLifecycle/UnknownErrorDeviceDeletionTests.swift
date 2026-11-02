import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// A device deletion the server answers `404 M_UNKNOWN` (client-server API `_index.md`, "Standard error response":
/// with `M_UNKNOWN` the status decides, here "not found"; ES 1.3.4, CR-W3-12), through the UI's command, the importer
/// and the work engine on the test clock, over the production coordinator and classifier and an in-process server.
@Suite(.scratchDirectory)
struct UnknownErrorDeviceDeletionTests {
    /// The server no longer knows the device, so the intent ends as already done
    /// (`DeleteDevicesOperation.notFoundMeaning`) instead of failing: its row is gone after one request.
    @Test func deletingDeviceAnswered404UnknownIsAlreadyDone() async throws {
        // Arrange
        let account = try AccountKey("0f0e0f0e0f0e0f0e0f0e0f0e0f0e0f0e")
        let wire = try InProcessWire.make(account: account)
        let deletion = RequestPattern(.post, "/_matrix/client/v3/delete_devices")
        wire.answerAlways(deletion, status: 404, errcode: "M_UNKNOWN")
        let store = try await E2EEStore.create(account: account)
        let context = OperationContext(
            sender: wire.coordinator, account: account, user: try UserId("@me:example.org"), homeserver: try HomeserverURL(validating: "https://example.org"),
            facts: FixedPolicyFacts(.legacy))
        var kinds = IntentKindRegistry()
        try AccountManagement.register(into: &kinds, context: context)
        var handlers = CommandHandlerRegistry()
        try handlers.register(DeviceManagementHandler(creator: IntentCreator(kinds: kinds)))
        let inbox = try await InboxWriter.open(store.location.paths, profile: ConnectionProfile(.app), sealing: TestSealingKey(), modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: .app, signals: CountingSignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: store.writer, handlers: handlers, time: wire.time.timeSource)
        let command = try Command(
            DeviceManagementCommand.delete(DeleteDevicesOperation(devices: [try DeviceId("GONEDEVICE")])), lane: .serial(.accountSecurity), origin: .ui)
        let intent = IntentID(try await submitter.submit(command).id)
        _ = try await importer.importPending()
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: wire.time.timeSource,
            jitter: .none)

        // Act
        let quiescence = try await engine.runUntilQuiescent()
        let header = try await store.read { txn throws(StoreFailure) in try IntentRecords.header(of: intent, in: txn) }
        let rowGone = if case .noRow = header { true } else { false }
        await engine.stop()

        // Assert
        #expect(quiescence == .waiting)
        #expect(rowGone)
        #expect(wire.server.count(matching: deletion) == 1)
    }
}
