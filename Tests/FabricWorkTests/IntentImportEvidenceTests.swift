import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// `IntentRecords.wasImported(_:in:)`, the evidence a follower reads that a command without an intent row left the inbox
/// (backbone 4.2, CR-W12-100): the `imported_command` tombstone, written by the pass that imports the command and pruned
/// by the next pass that reads the whole inbox without the command's row.
@Suite(.scratchDirectory) struct IntentImportEvidenceTests {
    /// A recorded send reads as not imported while it waits in the inbox, as imported after the pass that imports it,
    /// and as not imported again once the next pass, which no longer finds its row, prunes the tombstone; another
    /// command's tombstone never answers for it.
    @Test func tombstoneShowsTheImportFromItsPassUntilTheNextPassPrunesIt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let send = try Command(SendCommand(room: room, body: "once", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let other = try Command(SendCommand(room: room, body: "never recorded", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let owner = try await fixture.owner()
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())),
            time: ManualTimeSource().timeSource)
        _ = try await submitter.submit(send)

        // Act
        let waiting = try await Self.imported([send, other], in: owner)
        _ = try await importer.importPending()
        let afterItsPass = try await Self.imported([send, other], in: owner)
        _ = try await importer.importPending()
        let afterTheNextPass = try await Self.imported([send, other], in: owner)

        // Assert
        #expect(waiting == [false, false])
        #expect(afterItsPass == [true, false])
        #expect(afterTheNextPass == [false, false])
    }

    /// Whether each of `commands` reads as imported, in one snapshot of `owner`'s store.
    static func imported(_ commands: [Command], in owner: Owner) async throws -> [Bool] {
        let ids = commands.map { IntentID($0.id) }
        return try await owner.readers.read { snapshot throws(StoreFailure) in
            try ids.map { id throws(StoreFailure) in try IntentRecords.wasImported(id, in: snapshot) }
        }.value
    }
}
