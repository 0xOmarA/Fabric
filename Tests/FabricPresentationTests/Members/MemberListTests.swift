import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// The member list over a real account store (DC 9.3; backbone 5.5, STARTUP-09): partial data is labelled partial.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct MemberListTests {
    /// A room joined with lazily loaded members shows the members it has and labels the list partial with DC's
    /// reason, while a room joined with every member reads complete.
    @Test func partialMemberListIsLabelledPartial() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let lazy = try RoomId("!lazy:example.org")
        let full = try RoomId("!full:example.org")
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        try await store.join(full, name: "Full", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()

        // Act
        let lazyList = MemberListModel(room: lazy, reader: store.readers, feed: store.feed, scheduler: frames)
        let fullList = MemberListModel(room: full, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { lazyList.statistics.applications == 1 && fullList.statistics.applications == 1 }
        let lazyMembers = Self.labels(lazyList)
        let fullMembers = Self.labels(fullList)

        // Assert
        #expect(lazyList.coverage == .partial(.partialData))
        #expect(lazyMembers == [.named(UserText("Alice")), .named(UserText("Me"))])
        #expect(fullList.coverage == .complete)
        #expect(fullMembers == [.named(UserText("Alice")), .named(UserText("Bob")), .named(UserText("Me"))])
        await store.release()
    }

    /// The labels a list shows, in its order.
    static func labels(_ list: MemberListModel) -> [SenderLabel] {
        guard case .loaded(let output) = list.content else {
            return []
        }
        return output.items.map(\.label)
    }
}
