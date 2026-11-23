import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import Testing

/// Only a timeline with a usable boundary can expose a history command.
@MainActor
@Suite(.scratchDirectory)
struct TimelineEdgesTests {
    /// Without a stored timeline, the invitation preview has no cursor for Show Newer Messages.
    @Test func aPreviewWithoutStoredHistoryHasNoNewerMessagesAction() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!preview:example.org")

        // Act
        let probe = await TimelineProbe.open(store, room: room)
        let edges = probe.model.windowEdges
        let rows = probe.rows
        await store.release()

        // Assert
        #expect(rows.isEmpty)
        #expect(!edges.newer)
    }
}
