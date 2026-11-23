import AppKit
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The sidebar's list never shows a blank pane (the owner's report of 2026-11-22): a first read that fails says so with
/// Try Again in the rows' place, and Try Again reads the list again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomListStatesTests {
    /// Fails if the list stays blank after its first read failed, or if Try Again does not read it again.
    @Test func aFailedFirstReadSaysSoAndTryAgainReadsTheListAgain() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!general:example.org")
        try await store.joinAll([ListsRoom(room: room, name: "General")])
        let reader = FailingReader(store.readers)
        reader.failing(true)
        let window = RoomListWindow(store: store, reader: reader)

        // Act
        await window.run {
            if case .failed = window.model.content { return window.scheduler.state == .paused }
            return false
        }
        let retry = window.list.readFailureRetry
        let shownWhileFailed = window.list.shownRooms
        reader.failing(false)
        retry?.performClick(nil)
        await window.run { window.list.shownRooms == [room] && window.scheduler.state == .paused }
        let afterRetry = (window.list.shownRooms, window.list.readFailureRetry)
        window.close()
        await store.release()

        // Assert
        #expect(retry?.title == "Try Again")
        #expect(shownWhileFailed.isEmpty)
        #expect(afterRetry.0 == [room] && afterRetry.1 == nil)
    }
}
