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
/// is alive at the end. A form's wait for the account's owner ends with the quit instead of at its 10 s bound
/// (`OwnerAccess.runtime`; UNSTABLE-4: that wait, started as the quit released the account, outlived the quit's rest on
/// an idle manual clock).
@MainActor
@Suite(.scratchDirectory)
struct QuitEndsOpenReadsCompositionTests {
    /// Room 0's listing path, which the scene never answers.
    static let path = "/_matrix/client/v3/directory/list/room/!room0:fabric.test"

    /// Opens Room 0's Settings tab and returns once its listing read left, how many did.
    static func openTheListingRead(in open: OpenWindow) async throws -> Int {
        try await open.showRoomWithRows(open.rooms[0])
        open.window.openConversationDetails(tab: .settings)
        await open.scene.settle { !open.scene.transport.requests(.get, Self.path).isEmpty }
        return open.scene.transport.requests(.get, Self.path).count
    }

    /// Quits the app of `open`, which is referenced only weakly past the return.
    static func quit(_ open: OpenWindow) async -> AppRunEnd {
        await open.scene.quit(open.composition, run: open.run)
    }

    @Test func quittingWithAnUnansweredWindowReadLeavesNothingAlive() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [RoomAdminCardsReleaseCompositionTests.admin]])
        let scene = try #require(open).scene
        let asked = try await Self.openTheListingRead(in: try #require(open))

        // Act
        let end = await Self.quit(try #require(open))
        open = nil
        let rested = await scene.rest()
        let live = scene.time.activity.snapshot?.live

        // Assert
        #expect(asked == 1, "the listing read never left")
        #expect(end == .quit)
        #expect(rested == .resting)
        #expect(live == 0, "\(scene.restReport)")
    }
}
