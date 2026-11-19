import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Turning encryption on without the right (DC 9.4; the lead's decision of 2026-11-17): where the room's rules already
/// deny the account `m.room.encryption`, the press is refused at once with the level the account lacks, nothing is
/// queued and no hold is recorded, so the room's messages go as before.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptionRightCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")

    /// The room needs 50 for state and gives the account 0: Turn On is refused with that level, and no change is queued.
    @Test func turnOnBelowTheStateLevelIsRefusedAtThePress() async throws {
        // Arrange
        let power = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":0}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [power]])
        await open.waitUntilOwned()

        // Act
        let outcome = await open.session.surface.forms.settings.apply(.enableEncryption, in: Self.room)
        let writes = try await open.scene.intentStates(SetStateKind.id.rawValue, of: open.account.key)
        await open.close()

        // Assert
        #expect(outcome == .refused(.notPermitted(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.encryption"), level: 50)))))
        #expect(writes.isEmpty)
    }
}
