import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// A blocked person's messages in local search (DC 9.9, 14.5; `ignore_users.md`): the query leaves out every message
/// whose sender the account ignores, as the conversation and its threads do, and lists it again once they are unignored,
/// with no index work in between.
@Suite(.scratchDirectory)
struct IgnoredSenderSearchTests {
    /// The room of every test.
    static let room = TestIDs.room("ignored")

    /// Bob's message is on no page while Alice ignores him and on the next page once she no longer does; Alice's own
    /// message with the same term is listed throughout.
    @Test func anIgnoredSendersMessageIsListedOnlyOnceUnignored() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let bobs = TestEvent(
            id: TestIDs.event("bobs"), type: "m.room.message", sender: SearchStore.bob, timestamp: 2_000,
            content: ["msgtype": "m.text", "body": "quarterly figures"])
        let alices = TestEvent(
            id: TestIDs.event("alices"), type: "m.room.message", sender: SearchStore.alice, timestamp: 1_000,
            content: ["msgtype": "m.text", "body": "quarterly figures"])
        try await store.store([bobs, alices], in: Self.room)
        let before = try await store.searchAll("quarterly")

        // Act
        try await Self.setIgnored(SearchStore.bob, true, in: store)
        let ignored = try await store.searchAll("quarterly")
        try await Self.setIgnored(SearchStore.bob, false, in: store)
        let unignored = try await store.searchAll("quarterly")

        // Assert
        #expect(before.map(\.event) == [bobs.id, alices.id])
        #expect(ignored.map(\.event) == [alices.id])
        #expect(unignored.map(\.event) == [bobs.id, alices.id])
        await store.close()
    }

    /// Adds `user` to `ignored_user` or removes them, as the ignore list's sync write does.
    static func setIgnored(_ user: UserId, _ ignored: Bool, in store: SearchStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(user)
            try txn.execute(ignored ? IgnoredUserRowWrite.insert : IgnoredUserRowWrite.delete, nid, effect: .changes([.accountData: [.account]]))
        }
    }
}

/// Adds or removes one `ignored_user` row.
private enum IgnoredUserRowWrite: StoreStatement {
    /// Adds the user.
    case insert
    /// Removes the user.
    case delete

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
