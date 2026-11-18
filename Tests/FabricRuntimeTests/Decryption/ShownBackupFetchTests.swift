import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// A message of a conversation on screen whose room the full restore has not reached is fetched from the backup at
/// once (the owner's report of 2026-11-17: history on screen waited, and this Mac never used its backup for it). A
/// message of a conversation not shown waits for the restore, which takes every room in its turn.
@Suite(.scratchDirectory)
struct ShownBackupFetchTests {
    /// The backup is trusted and its key held here; the restore has not started. Bob's message in the room on screen
    /// starts one fetch of its session; his message of another session in the same room, decrypted while nothing is shown,
    /// starts none.
    @Test func aShownMessagesSessionIsFetchedBeforeTheRestoreReachesItsRoom() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make(backup: true)
        _ = try await UnitBackup.make(on: unit)
        let bob = try UserId("@bob:fabric.test")
        var shownSession = try Megolm.newOutbound()
        var otherSession = try Megolm.newOutbound()
        let shownMessage = try await unit.events(["$shown:fabric.test"], from: bob, session: &shownSession)
        let otherMessage = try await unit.events(["$other:fabric.test"], from: bob, session: &otherSession)
        let now = TestInstant.now
        let attention = AttentionFacts.app(
            AppAttention(
                window: .keyAndVisible, session: .active, lastInput: .last(now),
                timeline: .showing(
                    VisibleTimeline(
                        account: try AccountKey("00112233445566778899aabbccddeeff"), room: unit.room, thread: .main, liveEdge: .visible, rows: []))))
        let ingest = unit.ingest
        let room = unit.room

        // Act
        _ = try await unit.decrypt(otherMessage)
        let unshownFetches = try await unit.unit.intents(of: BackupFetchKind.id)
        _ = try await unit.unit.bound.writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: attention, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in try ingest.decryptRoomEvents(shownMessage, room: room, prepared: .none, in: &txn)
        }
        let shownFetches = try await unit.unit.intents(of: BackupFetchKind.id)
        let reason = try await unit.reason(of: shownMessage[0])

        // Assert
        #expect(unshownFetches == 0, "a message not on screen started a fetch before the restore reached its room")
        #expect(shownFetches == 1, "the message on screen waited for the restore")
        #expect(reason == .awaitingBackup)
    }
}
