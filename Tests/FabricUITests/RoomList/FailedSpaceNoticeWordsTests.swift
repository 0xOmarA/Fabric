import FabricCore
import FabricTestScratchTesting
import FabricUI
import Testing

/// N28M-18: when a space's conversations cannot be read the sidebar stays on what was open, under a header that names
/// it, so the notice names the space that failed by its rail name ("Probe Guild's conversations couldn't be loaded."),
/// never "this space", which read as Home failing; a space with no name yet is "This space".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FailedSpaceNoticeWordsTests {
    /// The rail's name is in the sentence; without one the sentence says "This space".
    @Test func theNoticeNamesTheSpaceThatFailed() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let window = RoomListWindow(store: store)
        let list = window.list
        let guild = try RoomId("!guild:example.org")
        let unnamed = try RoomId("!unnamed:example.org")
        list.spaceName = { $0 == guild ? "Probe Guild" : nil }

        // Act
        let named = list.failedSpaceSentence(for: guild)
        let plain = list.failedSpaceSentence(for: unnamed)
        window.close()
        await store.release()

        // Assert
        #expect(named == "\u{2068}Probe Guild\u{2069}’s conversations couldn’t be loaded. The list shows what you had open.")
        #expect(plain == "This space’s conversations couldn’t be loaded. The list shows what you had open.")
    }
}
