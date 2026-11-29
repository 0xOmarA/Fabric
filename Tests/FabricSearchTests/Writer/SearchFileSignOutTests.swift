import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// N28L-18: sign-out on the sealed attached search file leaves no record and no use fact, and gives every page the
/// clearing freed back to the disk, through the connection's own `search.`-qualified pragmas. The test that held it
/// (SearchFileRealFileTests.signOutEmptiesTheSealedFile) was removed as unstable: its file ran a passive checkpoint after
/// every commit, and under load such a pass held the log while sign-out truncated it ('.busy' after 5.7 s). Here the file's
/// checkpoints are manual, so nothing runs beside sign-out and the guarantee is read the same way on a loaded Mac.
@Suite(.scratchDirectory)
struct SearchFileSignOutTests {
    /// Two hundred messages and a use fact, then sign-out: no record, no use, no free page, and a smaller file.
    @Test func signOutLeavesNothingInTheSealedFile() async throws {
        // Arrange
        let file = try await RealSearchFile.make(policy: .manual)
        let messages = (0..<200).map { TestEvent.text("out-\($0)", "message to clear \($0) " + String(repeating: "padding ", count: 40), at: 1_700_000_000_000 + Int64($0)) }
        try await file.store.store(messages, in: SearchFileRealFileTests.room)
        _ = try await file.live.drain()
        try await file.live.recordUse(.openedConversation(SearchFileRealFileTests.room, atMs: 1_700_000_000_000))
        let recordsBefore = try await file.recordCount()
        let pagesBefore = try file.pragma("page_count")

        // Act
        try await file.live.signOut()

        // Assert
        let uses = try await file.connection.read { txn throws(StoreFailure) in try txn.query(RealFileProbe.uses, NoBindings()).first }
        #expect(recordsBefore == 200)
        #expect(try await file.recordCount() == 0)
        #expect(uses == 0)
        #expect(try file.pragma("freelist_count") == 0)
        #expect(try file.pragma("page_count") < pagesBefore)
        await file.close()
    }
}
