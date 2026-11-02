import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Following a Room Settings edit through the production composition (W14.10; CR-W12-100): `sync.editSharedDocument`
/// deletes a succeeded row, and so does a cancel, so the follower tells them apart by the edit's echo
/// (`shared_document_pending`), which only the kind's settlement deletes. The success path, where the follower waits for
/// sync's echo of the write after the row is gone, runs against tuwunel (`PowerLevelAndServerACLCapabilityTests`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsFollowCompositionTests {
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)

    /// A power-level edit cancelled before its request left (the scene's wire answers nothing, so it waits at its first
    /// read) ends withdrawn, though no read of the follower ever found its row: its echo stays in the store.
    @Test func cancelledPowerLevelEditEndsWithdrawnByItsEcho() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]])
        await open.waitUntilOwned()
        let surface = open.session.surface
        let settings = surface.admin.roomSettings
        let outcome = await settings.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: open.rooms[0])
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilImported(change.intent, in: open)
        let runtime = try #require(await surface.owner.runtime())
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        let cancelled = try await surface.owner.write { txn throws(StoreFailure) in try control.cancel(change.intent, in: &txn) }
        let end = await settings.follow(change)
        await open.close()

        // Assert
        #expect(cancelled == .cancelled)
        #expect(end == .withdrawn)
    }

    /// Returns once the store holds `intent`, read now and after each commit of the window's feed: the command is in the
    /// inbox once its producer returned, so the owner's import always comes.
    static func untilImported(_ intent: IntentID, in open: OpenWindow) async throws {
        let readers = try open.scene.readers(of: open.account.key)
        let imported = await CommitWait.until(feed: open.session.surface.feed) { () async -> Bool? in
            let found = try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                guard case .found = try IntentRecords.header(of: intent, in: snapshot) else {
                    return false
                }
                return true
            }.value
            return found == true ? true : nil
        }
        try #require(imported != nil)
    }
}
