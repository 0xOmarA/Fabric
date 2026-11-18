import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// This Mac's own uses of emoji (`OwnEmojiUses`, the emoji of text sent into encrypted conversations, which never reach
/// the synced list) live in the account's store, so signing out removes them with the rest: the sign-out's wipe retires
/// the account's whole directory (C66), and nothing of them is left anywhere.
@Suite(.scratchDirectory)
struct OwnEmojiSignOutTests {
    /// A use recorded in the account's store reads back from it; after the sign-out's wipe retires the account's
    /// directory, the store is gone.
    @Test func signingOutRemovesThisMacsOwnEmojiUses() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let stored = Mutex<[OwnEmojiUses.Use]>([])
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            try OwnEmojiUses.record(["🦊"], stayed: true, at: 1, in: &txn)
        }
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            let uses = try OwnEmojiUses.read(in: txn)
            stored.withLock { $0 = uses }
        }
        let pair = try WipingPair(unit, order: .appFirst)

        // Act
        let lease = try await pair.first.coordinator.acquireForWipe(account.key)
        try pair.retire(account.key)
        await lease.release()

        // Assert
        #expect(stored.withLock { $0 } == [OwnEmojiUses.Use(emoji: "🦊", lastUse: 1, lastStayed: true, stayedTotal: 1)])
        #expect(!unit.storeExists(account.key))
    }
}
