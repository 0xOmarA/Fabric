import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The room list over the production projections (`AccountComposition`, the notification ledger included) at a
/// small scale, in exact counts: a catch-up shows every room with its missed message as its preview, and the first
/// frame shows exactly one page of rooms from one reader transaction (the clauses of `CatchUpPresentationBudgetTests`
/// and `AppLaunchBudgetTests` in scripts/coverage-suspended.txt). Each row's preview goes through
/// `LatestMessageReader` and its authenticity through `TrustReader` (CR-W7-22).
@MainActor
@Suite(.scratchDirectory)
struct CatchUpRoomListTests {
    /// Joined rooms, each named after its index.
    static func rooms(_ count: Int) -> [RoomId] {
        (0..<count).map { try! RoomId("!catchup\($0):example.org") }
    }

    /// A list open before a catch-up: the catch-up's one commit carries a missed message in each of six rooms, and the
    /// list's next application shows all six rooms, newest first, each with its missed message as its preview.
    @Test func catchUpShowsEveryRoomWithItsMissedMessageAsItsPreview() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(6)
        try await store.joinAll(rooms, members: [PresentationStore.alice])
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        let missed = rooms.enumerated().map { TestMessage("$missed\($0.offset)", in: $0.element, body: "missed \($0.offset)", at: 1_700_000_100_000 + Int64($0.offset)) }

        // Act
        try await store.sync(missed)
        await frames.run { model.statistics.applications == 2 }
        let previews = Dictionary(uniqueKeysWithValues: model.content.items.map { ($0.id, $0.preview) })

        // Assert
        #expect(model.content.items.map(\.id) == rooms.reversed())
        #expect(previews == Dictionary(uniqueKeysWithValues: rooms.enumerated().map { ($0.element, RoomPreview.text(UserText("missed \($0.offset)"))) }))
        await store.release()
    }

    /// With three rooms more than a page cached, the list's first application shows exactly `pageRows` rooms, read in
    /// one reader transaction; the model holds no request sender, so nothing is requested before it.
    @Test func firstFrameShowsExactlyOnePageOfRoomsFromOneRead() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(RoomListModel.pageRows + 3)
        try await store.joinAll(rooms)
        let reader = CountingReader(store.readers)
        let frames = TestFrames()

        // Act
        let model = RoomListModel(
            own: PresentationStore.own, reader: reader, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }

        // Assert
        #expect(model.content.items.count == RoomListModel.pageRows)
        #expect(reader.reads == 1)
        #expect(model.statistics.readsStarted == 1)
        await store.release()
    }
}
