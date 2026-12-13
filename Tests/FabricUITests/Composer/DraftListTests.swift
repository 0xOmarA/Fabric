import FabricCore
import FabricRichText
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
@testable import FabricUI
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

    @Test func aListedReplyCanResumeWithItsSelectionButNeverAfterSendingOrDeletion() async throws {
        let url = try TestScratch.newFolder(named: "draft-resume").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let key = DraftKey(account: account, room: ComposerFixture.room, thread: .thread(root: try EventId("$thread")))
        let position = DraftEditingPosition(selection: NSRange(location: 2, length: 3), firstCharacter: 0, lineOffset: 0)
        let original = Self.text("Hand off")
        try await store.save(original, position: position, for: key)
        let keeper = DraftKeeper(store: store)
        #expect(keeper.listedReply(for: key) == nil)
        _ = try await keeper.drafts(of: account)
        #expect(keeper.listedReply(for: key)?.position == position)
        #expect(keeper.listedReply(for: key)?.read == .saved(original))
        let next = Self.text("Hand off to Jules")
        try await keeper.save(next, for: key)
        #expect(keeper.listedReply(for: key)?.read == .saved(next))
        try await keeper.markSending(next, as: TransactionId.generate(), for: key)
        #expect(keeper.listedReply(for: key) == nil)
        _ = try await keeper.drafts(of: account)
        #expect(keeper.listedReply(for: key) == nil)
        try await keeper.save(original, for: key)
        try await keeper.delete(key)
        #expect(keeper.listedReply(for: key) == nil)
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
