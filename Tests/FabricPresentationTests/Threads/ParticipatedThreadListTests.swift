import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The Threads page's list (DESIGN.md 3.4.3, Slack's Threads view): every thread the account took part in, across its
/// rooms, the thread with the newest reply first, each with its room and its room's name; a thread the account took no
/// part in is not listed, and a reply in any room re-reads the list.
@MainActor
@Suite(.scratchDirectory)
struct ParticipatedThreadListTests {
    /// The first room.
    nonisolated static let design = try! RoomId("!design:example.org")
    /// The second room.
    nonisolated static let ops = try! RoomId("!ops:example.org")

    /// The account's own thread in Design, which alice answered, alice's thread in Ops, which the account answered later,
    /// and alice's thread in Design, which only bob answered: the page lists the account's two, newest reply first, each
    /// with its room and that room's name.
    @Test func threadsTheAccountTookPartInListAcrossRoomsNewestFirst() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$mine", in: Self.design, from: PresentationStore.me, body: "my question", at: 1_700_000_100_000),
            TestMessage("$theirs", in: Self.ops, body: "alice asks", at: 1_700_000_110_000),
            TestMessage("$others", in: Self.design, body: "alice asks bob", at: 1_700_000_120_000),
        ])
        try await store.sync([Self.reply("$mine-alice", to: "$mine", in: Self.design, from: PresentationStore.alice, at: 1_700_000_300_000)])
        try await store.sync([Self.reply("$theirs-me", to: "$theirs", in: Self.ops, from: PresentationStore.me, at: 1_700_000_400_000)])
        try await store.sync([Self.reply("$others-bob", to: "$others", in: Self.design, from: PresentationStore.bob, at: 1_700_000_500_000)])
        let frames = TestFrames()
        let threads = Self.model(over: store, frames: frames)

        // Act
        await frames.run { threads.statistics.applications == 1 }
        let items = IgnoredThreadListTests.items(of: threads)

        // Assert
        #expect(items.map(\.id.rawValue) == ["$theirs", "$mine"])
        #expect(items.map(\.room) == [Self.ops, Self.design])
        #expect(items.map { Self.name(of: $0) } == ["Ops", "Design"])
        #expect(threads.room == nil)
        await store.release()
    }

    /// The account answers its older thread in the other room: the list, which follows every room, re-reads and shows
    /// that thread first.
    @Test func aReplyInAnyRoomMovesItsThreadToTheTop() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$first", in: Self.design, from: PresentationStore.me, body: "first", at: 1_700_000_100_000),
            TestMessage("$second", in: Self.ops, from: PresentationStore.me, body: "second", at: 1_700_000_110_000),
        ])
        try await store.sync([Self.reply("$first-alice", to: "$first", in: Self.design, from: PresentationStore.alice, at: 1_700_000_200_000)])
        try await store.sync([Self.reply("$second-alice", to: "$second", in: Self.ops, from: PresentationStore.alice, at: 1_700_000_300_000)])
        let frames = TestFrames()
        let threads = Self.model(over: store, frames: frames)
        await frames.run { threads.statistics.applications == 1 }
        let before = IgnoredThreadListTests.items(of: threads).map(\.id.rawValue)

        // Act
        try await store.sync([Self.reply("$first-me", to: "$first", in: Self.design, from: PresentationStore.me, at: 1_700_000_400_000)])
        await frames.run { threads.statistics.applications == 2 }
        let after = IgnoredThreadListTests.items(of: threads)

        // Assert
        #expect(before == ["$second", "$first"])
        #expect(after.map(\.id.rawValue) == ["$first", "$second"])
        #expect(after.first?.latest.rawValue == "$first-me")
        await store.release()
    }

    /// A store with both rooms joined by the account, alice and bob.
    nonisolated static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(design, name: "Design", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.join(ops, name: "Ops", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// The account's threads across its rooms over `store`, which ask no server for a thread list.
    static func model(over store: PresentationStore, frames: TestFrames) -> ThreadListModel {
        ThreadListModel(
            scope: .participated, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, history: nil, events: RecordingFetches(), clock: ManualClock(),
            cardReplies: 0)
    }

    /// A thread reply of `sender` to `root` in `room`.
    nonisolated static func reply(_ id: String, to root: String, in room: RoomId, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)"}}"#,
            at: timestamp)
    }

    /// The name of the room of `item`'s thread, as its card's head shows it.
    static func name(of item: ThreadListItem) -> String? {
        guard case .named(let name) = item.conversation.name else {
            return nil
        }
        return name.revealForDisplay()
    }
}
