import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The reads presentation and the ledger take of outgoing items (DC 12.3, 12.8; PN 1.7.3): the repository's merged
/// items and failures, and the notification responses that did not go out.
@Suite(.scratchDirectory)
struct OutgoingReadTests {
    /// Items render in one order: the store's rows by queue position, then inbox rows not yet imported; an item is
    /// shown once whichever source holds it.
    @Test func itemsMergeStoreRowsAndInboxRowsInDisplayOrder() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let imported = try SendHarness.text("imported")
        let waiting = try SendHarness.text("still in the inbox")
        try await harness.submit(imported)
        _ = try await SendSubmitter(submitter: harness.submitter, submissions: harness.submissions).submit(waiting, origin: .ui)

        // Act
        let items = try await harness.repository.items(in: SendHarness.room)

        // Assert
        #expect(items.map(\.transaction) == [imported.transaction, waiting.transaction])
        #expect(items.map(\.source) == [.store, .inbox])
        #expect(items.map(\.phase) == [.queued, .queued])
    }

}
