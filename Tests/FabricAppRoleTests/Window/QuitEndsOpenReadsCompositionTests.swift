import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// A read the window started for an account and the server never answers does not outlive the quit: with Room Settings'
/// directory listing read in flight (`GET /directory/list/room/{roomId}`, which the scene holds unanswered), quitting
/// ends the app's run, the scene comes to rest within the teardown's own bounds (`AppScene.quit`: the quit's hang-ups
/// wait at most `AccountCalls.quitHangUpBound`, and the run ends once every lease ended), and no tracked task of the app
/// is alive at the end.
@MainActor
@Suite(.scratchDirectory)
struct QuitEndsOpenReadsCompositionTests {
    /// Room 0's listing path, which the scene never answers.
    static let path = "/_matrix/client/v3/directory/list/room/!room0:fabric.test"

    @Test func quittingWithAnUnansweredWindowReadLeavesNothingAlive() async throws {
        // Arrange
        let shown = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [RoomAdminCardsReleaseCompositionTests.admin]])
        let scene = shown.scene
        try await shown.showRoomWithRows(shown.rooms[0])
        shown.window.openConversationDetails(tab: .settings)
        await scene.settle { !scene.transport.requests(.get, Self.path).isEmpty }
        let asked = scene.transport.requests(.get, Self.path).count

        // Act
        let end = await scene.quit(shown.composition, run: shown.run)
        let rested = await scene.rest()
        let live = scene.time.activity.snapshot?.live

        // Assert
        #expect(asked == 1, "the listing read never left")
        #expect(end == .quit)
        #expect(rested == .resting)
        #expect(live == 0, "\(scene.restReport)")
    }
}
