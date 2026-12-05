import FabricCore
import FabricRichText
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The Drafts & sent page's drafts: every unsent draft of the account, held ones included, the most recently saved first.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DraftListTests {
    /// Three saved drafts, one of them taken by a send, and one the keeper holds because its save failed: the list has the
    /// held draft, then the two unsent ones, newest save first, with their threads.
    @Test func listsHeldAndSavedDraftsNewestFirstWithoutSends() async throws {
        // Arrange
        let url = try TestScratch.newFolder(named: "draft-list").appending(path: "ui.sqlite")
        let clock = Mutex<Int64>(0)
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey()) {
            clock.withLock { value in
                value += 1
                return value
            }
        }
        let account = ComposerFixture.account
        let first = DraftKey(account: account, room: ComposerFixture.room, thread: .main)
        let threaded = DraftKey(account: account, room: try RoomId("!two:example.org"), thread: .thread(root: try EventId("$root")))
        let sending = DraftKey(account: account, room: try RoomId("!three:example.org"), thread: .main)
        let held = DraftKey(account: account, room: try RoomId("!four:example.org"), thread: .main)
        try await store.save(Self.text("first"), for: first)
        try await store.save(Self.text("in a thread"), for: threaded)
        try await store.markSending(Self.text("on its way"), as: TransactionId.generate(), for: sending)
        let keeper = DraftKeeper(store: FailingSaves(store: store)) { 100 }
        try? await keeper.save(Self.text("not saved yet"), for: held)

        // Act
        let listed = try await keeper.drafts(of: account)

        // Assert
        #expect(listed.map(\.key) == [held, threaded, first])
        #expect(listed.map(\.document) == [Self.text("not saved yet"), Self.text("in a thread"), Self.text("first")])
        #expect(listed.map(\.savedAt) == [100, 2, 1])
    }

    /// A document of one paragraph of `words`.
    static func text(_ words: String) -> RichDocument {
        RichDocument(blocks: [.paragraph([.text(words)])])
    }
}

/// A drafts file whose saves fail, listing what `store` holds.
private struct FailingSaves: DraftStoring {
    /// The file listed.
    let store: DraftStore

    /// Fails.
    func save(_ document: RichDocument, for key: DraftKey) async throws(DraftStoreFailure) {
        throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "test")))
    }

    /// The file's draft.
    func draft(for key: DraftKey) async throws(StoreFailure) -> DraftRead {
        try await store.draft(for: key)
    }

    /// Deletes the file's draft.
    func delete(_ key: DraftKey) async throws(StoreFailure) {
        try await store.delete(key)
    }

    /// The file's drafts.
    func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing] {
        try await store.drafts(of: account)
    }
}
