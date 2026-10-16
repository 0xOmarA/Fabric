import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 16's pruning phase through the job the runtime registers.
@Suite(.scratchDirectory)
struct StoragePruningTests {
    /// DC 16 "`space_hierarchy_cache`: pages of spaces no longer joined deleted", DC 9.6 "Unjoined intermediates":
    /// two cached pages each for a joined space, one the account left, one it was banned from, one it is invited to
    /// and one the store has never seen (an unjoined subspace or a previewed space). A compaction run deletes the
    /// pages of the left and the banned space and keeps the other three, whose pages the space browser still reads.
    @Test func hierarchyPagesOfSpacesNoLongerJoinedArePruned() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let joined = try RoomId("!joined:example.org")
        let left = try RoomId("!left:example.org")
        let banned = try RoomId("!banned:example.org")
        let invited = try RoomId("!invited:example.org")
        let unknown = "!unknown:example.org"
        for space in [joined, left, banned, invited] {
            try await store.join(space)
            try await store.cacheHierarchy(of: space.rawValue, pages: 2)
        }
        try await store.cacheHierarchy(of: unknown, pages: 2)
        try await store.setMembership(of: left, to: .left)
        try await store.setMembership(of: banned, to: .banned)
        try await store.setMembership(of: invited, to: .invited)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy()))
        var pages: [Int64] = []
        for space in [joined.rawValue, left.rawValue, banned.rawValue, invited.rawValue, unknown] {
            pages.append(try await store.hierarchyPages(of: space))
        }

        // Assert
        #expect(pages == [2, 0, 0, 2, 2])
        await store.release()
    }
}
