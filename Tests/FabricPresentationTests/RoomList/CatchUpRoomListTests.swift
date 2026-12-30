import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The room list over the production projections (`AccountComposition`, the notification ledger included) at a
/// small scale, in exact counts: a catch-up shows every room with its missed message as its preview and reaches the
/// view at most once per frame from reads that never run on the main thread (BB-A8, BB 6.2; ES-B16's gating half), and
/// the first frame shows exactly one page of rooms from one reader transaction (the count clauses of the deleted
/// `CatchUpPresentationBudgetTests` and `AppLaunchBudgetTests`). Each row's preview goes through `LatestMessageReader`
/// and its authenticity through `TrustReader` (CR-W7-22).
@MainActor
@Suite(.scratchDirectory)
struct CatchUpRoomListTests {
    /// Joined rooms, each named after its index.
    static func rooms(_ count: Int) -> [RoomId] {
        (0..<count).map { try! RoomId("!catchup\($0):example.org") }
    }

    /// A list open before a catch-up: the catch-up's one commit carries a missed message in each of six rooms, and the
    /// list's next application shows all six rooms in display order, each with its missed message as its preview.
    @Test func catchUpShowsEveryRoomWithItsMissedMessageAsItsPreview() async throws {
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(6)
        try await store.joinAll(rooms, members: [PresentationStore.alice])
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        let missed = rooms.enumerated().map { TestMessage("$missed\($0.offset)", in: $0.element, body: "missed \($0.offset)", at: 1_700_000_100_000 + Int64($0.offset)) }

        try await store.sync(missed)
        await frames.run { model.statistics.applications == 2 }
        let previews = Dictionary(uniqueKeysWithValues: model.content.items.map { ($0.id, $0.preview) })

        #expect(model.content.items.map(\.id) == rooms)
        #expect(previews == Dictionary(uniqueKeysWithValues: rooms.enumerated().map { ($0.element, RoomPreview.text(UserText("missed \($0.offset)"))) }))
        await store.release()
    }

    @Test(arguments: [false, true])
    func changingDMOrderWhileInHomeDoesNotOfferTheOldOrder(prepared: Bool) async throws {
        let store = try await PresentationStore.composed()
        let first = try RoomId("!first:example.org")
        let second = try RoomId("!second:example.org")
        try await store.joinAll([first, second], members: [PresentationStore.alice])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!first:example.org","!second:example.org"]}"#)
        try await store.sync([
            TestMessage("$early", in: second, body: "Will the guides be ready?", at: 1_700_000_100_000),
            TestMessage("$later", in: first, body: "Will you be here?", at: 1_700_000_105_000)
        ])
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard())
        model.setFilter(.people)
        await frames.run { model.hasCurrentPage }
        try #require(model.content.items.map(\.id) == [first, second])
        model.setFilter(.all)
        await frames.run { model.hasCurrentPage }
        if prepared { await model.prepareFilter(.people) }
        try await store.sync([TestMessage("$new", in: second, body: "I can collect them now", at: 1_700_000_110_000)])
        await frames.run { model.hasCurrentPage }

        let immediate = model.setFilter(.people)
        if immediate { #expect(model.content.items.map(\.id) == [second, first]) }
        await frames.run { model.hasCurrentPage }
        #expect(model.content.items.map(\.id) == [second, first])
        await store.release()
    }

    /// A tall sidebar loads two pages before leaving Home. Neither the synchronous return nor
    /// the live refresh may replace that list with the first page, even after changes in DMs.
    @Test func returningHomeKeepsLoadedDepthAndRefreshesMembership() async throws {
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(RoomListModel.pageRows + 15)
        try await store.joinAll(rooms)
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard())
        await frames.run { model.content.items.count == RoomListModel.pageRows }
        model.loadMore()
        await frames.run { model.content.items.count == rooms.count }
        let before = model.content.items

        model.setFilter(.people)
        await frames.run { model.hasCurrentPage }
        let prepared = await model.prepareFilter(.all)
        #expect(prepared?.items == before)
        let joined = try RoomId("!new:example.org")
        try await store.join(joined, name: "New channel")

        let hadPage = model.setFilter(.all)
        #expect(hadPage)
        #expect(model.content.items == before)
        #expect(!model.hasCurrentPage)
        await frames.run { model.hasCurrentPage }
        #expect(Set(model.content.items.map(\.id)) == Set(rooms + [joined]))

        model.setFilter(.people)
        await frames.run { model.hasCurrentPage }
        model.setFilter(.all)
        #expect(Set(model.content.items.map(\.id)) == Set(rooms + [joined]))
        await frames.run { model.hasCurrentPage }
        #expect(model.content.items.count == rooms.count + 1)
        await store.release()
    }

    /// A visit to DMs should be enough time to ready Home, even on the second visit and after a membership change.
    @Test func preparingPreviousScopeRefreshesItsSnapshotBeforeSelection() async throws {
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(RoomListModel.pageRows + 4)
        try await store.joinAll(rooms)
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard())
        await frames.run { model.content.items.count == RoomListModel.pageRows }
        model.loadMore()
        await frames.run { model.content.items.count == rooms.count }
        model.setFilter(.people)
        await frames.run { model.hasCurrentPage }
        await model.prepareFilter(.all)
        let joined = try RoomId("!another:example.org")
        try await store.join(joined, name: "Another channel")

        let page = await model.prepareFilter(.all)
        let expected = Set(rooms + [joined])
        let before = model.filter
        let displayed = model.setFilter(.all)
        let current = model.hasCurrentPage
        let duringHandoff = try RoomId("!during-handoff:example.org")
        try await store.join(duringHandoff, name: "Between frames")

        #expect(Set(page?.items.map(\.id) ?? []) == expected)
        #expect(before == .people)
        #expect(displayed && current)
        #expect(!model.hasCurrentPage)
        #expect(Set(model.content.items.map(\.id)) == expected)
        await frames.run { model.hasCurrentPage }
        #expect(Set(model.content.items.map(\.id)) == expected.union([duringHandoff]))
        await store.release()
    }

    /// A catch-up of five commits over more rooms than a page, applied by hand-driven frames in a scripted order: two
    /// commits land before a frame, a third while that frame's read is held, and the last two land together. Every frame
    /// applies at most once and nothing is applied between frames; the three reads the five commits need are the three
    /// applications, every commit's record is drained once, no read starts on the main thread, and the grown list shows
    /// every room with its missed message as its preview.
    @Test func catchUpAppliesAtMostOnceToTheUIPerFrame() async throws {
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(2 * RoomListModel.pageRows + 10)
        try await store.joinAll(rooms, members: [PresentationStore.alice])
        let reader = CountingReader(store.readers)
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: reader, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.content.items.count == RoomListModel.pageRows }
        model.loadMore()
        await frames.run { model.content.items.count == 2 * RoomListModel.pageRows }
        model.loadMore()
        await frames.run { model.content.items.count == rooms.count }
        let commits = store.feed.subscribeToEveryCommit()
        let missed = rooms.enumerated().map { TestMessage("$offline\($0.offset)", in: $0.element, body: "offline \($0.offset)", at: 1_700_000_100_000 + Int64($0.offset)) }
        let size = missed.count / 5
        let segments = (0..<5).map { Array(missed[($0 * size)..<($0 == 4 ? missed.count : ($0 + 1) * size)]) }
        let before = model.statistics
        var perFrame = FrameApplications(model: model)

        reader.holdNextRead()
        try await store.sync(segments[0])
        try await store.sync(segments[1])
        await perFrame.run(frames) { model.statistics.readsStarted == before.readsStarted + 1 }
        await reader.untilHeld()
        try await store.sync(segments[2])
        await perFrame.run(frames) { model.statistics.recordsDrained == before.recordsDrained + 3 }
        reader.releaseHeld()
        await perFrame.run(frames) { model.statistics.applications == before.applications + 2 }
        try await store.sync(segments[3])
        try await store.sync(segments[4])
        await perFrame.run(frames) { model.statistics.applications == before.applications + 3 }
        let committed = commits.drain().count
        let after = model.statistics
        let previews = Dictionary(uniqueKeysWithValues: model.content.items.map { ($0.id, $0.preview) })

        #expect(perFrame.applied.allSatisfy { $0 <= 1 })
        #expect(perFrame.applied.reduce(0, +) == 3)
        #expect(perFrame.betweenFrames == 0)
        #expect(committed == 5)
        #expect(after.readsStarted - before.readsStarted == 3)
        #expect(after.recordsDrained - before.recordsDrained == committed)
        #expect(reader.readsOnMainThread == 0)
        #expect(model.content.items.count == rooms.count)
        #expect(previews == Dictionary(uniqueKeysWithValues: rooms.enumerated().map { ($0.element, RoomPreview.text(UserText("offline \($0.offset)"))) }))
        await store.release()
    }

    /// With three rooms more than a page cached, the list's first application shows exactly `pageRows` rooms, read in
    /// one reader transaction; the model holds no request sender, so nothing is requested before it.
    @Test func firstFrameShowsExactlyOnePageOfRoomsFromOneRead() async throws {
        let store = try await PresentationStore.composed()
        let rooms = Self.rooms(RoomListModel.pageRows + 3)
        try await store.joinAll(rooms)
        let reader = CountingReader(store.readers)
        let frames = TestFrames()

        let model = RoomListModel(
            own: PresentationStore.own, reader: reader, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }

        #expect(model.content.items.count == RoomListModel.pageRows)
        #expect(reader.reads == 1)
        #expect(model.statistics.readsStarted == 1)
        await store.release()
    }
}

/// The applications a room list made at each hand-driven frame and between frames, so a test checks "at most one
/// application per frame, none outside a frame" (BB-A8) in exact numbers.
@MainActor
struct FrameApplications {
    /// The model counted.
    let model: RoomListModel
    /// The applications of each frame run, in order.
    private(set) var applied: [Int] = []
    /// Applications made while no frame ran.
    private(set) var betweenFrames = 0
    /// The model's applications after the last frame.
    private var lastSeen: Int

    /// Counts from `model`'s applications now.
    init(model: RoomListModel) {
        self.model = model
        lastSeen = model.statistics.applications
    }

    /// Runs frames as clients ask for them until `done` holds after a frame (or the test is cancelled), recording each
    /// frame's applications and any made since the frame before.
    mutating func run(_ frames: TestFrames, until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await frames.nextRequest()
            let start = model.statistics.applications
            betweenFrames += start - lastSeen
            frames.tick()
            lastSeen = model.statistics.applications
            applied.append(lastSeen - start)
        }
    }
}
