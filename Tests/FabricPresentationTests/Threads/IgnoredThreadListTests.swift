import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Ignored users in the thread list (DC 8.5, 9.9; `ignore_users.md`): roots an ignored user sent are not listed, a
/// thread's place follows its newest shown reply, the limit counts shown threads, and a change of the ignore list alone
/// re-reads the open list.
@MainActor
@Suite(.scratchDirectory)
struct IgnoredThreadListTests {
    /// The room.
    nonisolated static let room = try! RoomId("!ignored-threads:example.org")

    /// Bob's thread leaves the open list once he is ignored (only the ignore list changes) and comes back once he is
    /// not; alice's thread stays.
    @Test func threadListHidesRootsOfIgnoredUsersUntilUnignored() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$alice-root", in: Self.room, body: "alice asks", at: 1_700_000_100_000),
            TestMessage("$bob-root", in: Self.room, from: PresentationStore.bob, body: "bob asks", at: 1_700_000_200_000),
            Self.reply("$a1", to: "$alice-root", from: PresentationStore.alice, at: 1_700_000_300_000),
            Self.reply("$b1", to: "$bob-root", from: PresentationStore.alice, at: 1_700_000_400_000),
        ])
        let frames = TestFrames()
        let threads = Self.model(over: store, frames: frames)
        await frames.run { threads.statistics.applications == 1 }
        let before = Self.roots(of: threads)

        // Act
        try await Self.setIgnored(.insert, in: store)
        await frames.run { threads.statistics.applications == 2 }
        let ignored = Self.roots(of: threads)
        try await Self.setIgnored(.delete, in: store)
        await frames.run { threads.statistics.applications == 3 }
        let restored = Self.roots(of: threads)

        // Assert
        #expect(before == ["$bob-root", "$alice-root"])
        #expect(ignored == ["$alice-root"])
        #expect(restored == ["$bob-root", "$alice-root"])
        await store.release()
    }

    /// Thread A's newest reply is bob's and the newest of all, thread B's newest reply is newer than A's newest shown one:
    /// while bob is ignored B comes first, and A shows its shown reply as the latest.
    @Test func hiddenReplyDoesNotMoveThreadUp() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$a", in: Self.room, body: "thread a", at: 1_700_000_100_000),
            TestMessage("$b", in: Self.room, body: "thread b", at: 1_700_000_110_000),
        ])
        try await store.sync([Self.reply("$a-alice", to: "$a", from: PresentationStore.alice, at: 1_700_000_200_000)])
        try await store.sync([Self.reply("$b-alice", to: "$b", from: PresentationStore.alice, at: 1_700_000_300_000)])
        try await store.sync([Self.reply("$a-bob", to: "$a", from: PresentationStore.bob, at: 1_700_000_400_000)])
        let frames = TestFrames()
        let threads = Self.model(over: store, frames: frames)
        await frames.run { threads.statistics.applications == 1 }
        let before = Self.items(of: threads)

        // Act
        try await Self.setIgnored(.insert, in: store)
        await frames.run { threads.statistics.applications == 2 }
        let ignored = Self.items(of: threads)

        // Assert
        #expect(before.map(\.id.rawValue) == ["$a", "$b"])
        #expect(ignored.map(\.id.rawValue) == ["$b", "$a"])
        #expect(ignored.map(\.latest.rawValue) == ["$b-alice", "$a-alice"])
        #expect(ignored.map(\.replies) == [.exact(1), .exact(1)])
        await store.release()
    }

    /// With a page of two threads, the three newest of which one bob rooted, the page holds the two newest threads that
    /// show once bob is ignored, not one: the limit counts shown threads.
    @Test func limitCountsShownRoots() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$one", in: Self.room, body: "one", at: 1_700_000_100_000),
            TestMessage("$two", in: Self.room, body: "two", at: 1_700_000_110_000),
            TestMessage("$bob", in: Self.room, from: PresentationStore.bob, body: "bob", at: 1_700_000_120_000),
        ])
        try await store.sync([Self.reply("$r1", to: "$one", from: PresentationStore.alice, at: 1_700_000_200_000)])
        try await store.sync([Self.reply("$r2", to: "$two", from: PresentationStore.alice, at: 1_700_000_300_000)])
        try await store.sync([Self.reply("$r3", to: "$bob", from: PresentationStore.alice, at: 1_700_000_400_000)])
        try await Self.setIgnored(.insert, in: store)
        let definition = ThreadListDefinition(own: PresentationStore.own)
        let parameters = ThreadListParameters(
            room: Self.room, rows: PageRows(clamping: 2), formatter: store.timelineContext(frames: TestFrames()).formatter)

        // Act
        let page = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value

        // Assert
        #expect(page.roots.map(\.id.rawValue) == ["$two", "$one"])
        await store.release()
    }

    /// A store with the room joined by the account, alice and bob.
    nonisolated static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Threads", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// The room's thread list over `store`, without a server thread list.
    static func model(over store: PresentationStore, frames: TestFrames) -> ThreadListModel {
        ThreadListModel(
            room: room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, history: ScriptedThreadHistory([.notOwned]), events: RecordingFetches(), clock: ManualClock())
    }

    /// A thread reply of `sender` to `root`.
    nonisolated static func reply(_ id: String, to root: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)"}}"#,
            at: timestamp)
    }

    /// Ignores or unignores bob as the sync write of `m.ignored_user_list` does: the `ignored_user` row, with account data
    /// marked at the account and at the rooms bob is in.
    nonisolated static func setIgnored(_ write: ThreadIgnoreWrite, in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(write, try txn.intern(PresentationStore.bob), effect: .changes([.accountData: [.account, .room(room)]]))
        }
    }

    /// The threads shown.
    static func items(of threads: ThreadListModel) -> [ThreadListItem] {
        guard case .loaded(let output) = threads.content else {
            return []
        }
        return output.items
    }

    /// The roots shown, as text.
    static func roots(of threads: ThreadListModel) -> [String] {
        items(of: threads).map(\.id.rawValue)
    }
}

/// Adds or removes bob's `ignored_user` row.
enum ThreadIgnoreWrite: StoreStatement {
    /// Adds the user.
    case insert
    /// Removes the user.
    case delete

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
