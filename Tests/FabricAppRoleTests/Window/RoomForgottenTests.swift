import FabricAccount
import FabricAppRole
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// How the window reads a forget's end from the store (`RoomForgotten`, DC 10.5): the forget's intent is deleted in
/// the transaction that records the server's answer and ends the room's hold, and a later import pass prunes the
/// import's tombstone, so a follower that reads late finds no trace of the intent at all.
@MainActor
@Suite(.scratchDirectory)
struct RoomForgottenTests {
    /// With no row of the intent and no tombstone (the store as a late reader finds it): the forget took effect once
    /// the room's hold is gone, and not while the room is still held.
    @Test func aForgetReadAfterItsTombstoneWasPrunedEndsByTheRoomsHold() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let room = try RoomId("!room0:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Room 0")], in: account)
        try await scene.leave(room, sender: AppScene.alice, reason: nil, in: account)
        let effect = RoomForgotten(room: room, user: AppScene.me, intent: IntentID.random())
        let whileHeld = try await scene.read(account) { snapshot throws(StoreFailure) in try effect.holds(in: snapshot) }

        // Act
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            try HeldRooms.release(room, in: &txn)
        }
        let afterRelease = try await scene.read(account) { snapshot throws(StoreFailure) in try effect.holds(in: snapshot) }

        // Assert
        #expect(whileHeld == false)
        #expect(afterRelease)
    }
}
