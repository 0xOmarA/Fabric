import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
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
        let lazyList = MemberListModel(room: lazy, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        let fullList = MemberListModel(room: full, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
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

    /// Opening the list of a lazily loaded room asks for the room's whole member list exactly once, however many reads
    /// follow; the list of a complete room asks nothing (DC 9.3 "fetch on open", R169).
    @Test func openingAPartialMemberListLoadsAllMembers() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let lazy = try RoomId("!lazy:example.org")
        let full = try RoomId("!full:example.org")
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        try await store.join(full, name: "Full", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()
        let lazyLoading = RecordingMemberLoading()
        let fullLoading = RecordingMemberLoading()

        // Act
        let lazyList = MemberListModel(room: lazy, reader: store.readers, feed: store.feed, scheduler: frames, loading: lazyLoading)
        let fullList = MemberListModel(room: full, reader: store.readers, feed: store.feed, scheduler: frames, loading: fullLoading)
        await frames.run { lazyList.statistics.applications == 1 && fullList.statistics.applications == 1 }
        let lazyAsked = lazyList.wholeListRequest
        if case .asked = lazyAsked {
            await lazyLoading.untilRequests(1)
        }
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice, PresentationStore.bob], lazyMembers: .lazy)
        await frames.run { lazyList.statistics.applications == 2 }

        // Assert
        #expect(lazyAsked == .asked)
        #expect(fullList.wholeListRequest == .notAsked)
        #expect(lazyList.coverage == .partial(.partialData))
        #expect(lazyLoading.rooms == [lazy])
        #expect(fullList.coverage == .complete)
        #expect(fullLoading.rooms.isEmpty)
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

/// Records each whole-list request a member list makes, so a test can wait for the n-th.
final class RecordingMemberLoading: MemberListLoading {
    /// The rooms asked for, in order.
    private let asked = Mutex<[RoomId]>([])
    /// Counts the requests for waiters.
    private let calls = CountWaiters()

    /// The rooms asked for so far.
    var rooms: [RoomId] {
        asked.withLock { $0 }
    }

    /// Records `room`.
    func loadAllMembers(of room: RoomId) async {
        asked.withLock { $0.append(room) }
        calls.increment()
    }

    /// Returns once `count` requests were made.
    func untilRequests(_ count: Int) async {
        _ = await calls.wait(atLeast: count)
    }
}
