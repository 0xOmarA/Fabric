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
    @Test func filesStayWithTheirRoomAndThreadUntilRemovedOrTheSessionEnds() async throws {
        let url = try TestScratch.newFolder(named: "draft-attachments").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey()) { 1 }
        let account = ComposerFixture.account
        let main = TimelineKey(account: account, room: ComposerFixture.room, thread: .main)
        let reply = TimelineKey(account: account, room: ComposerFixture.room, thread: .thread(root: try EventId("$root")))
        let keeper = DraftKeeper(store: store) { 10 }
        let photo = ComposerAttachment.image(Data([1, 2, 3]), typeIdentifier: "public.png")
        let file = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "proof.pdf"))

        keeper.keepFiles([photo], for: reply)

        #expect(try await keeper.roomsWithDrafts(of: account) == [main.room])
        #expect(try await store.drafts(of: account).isEmpty)
        #expect(keeper.replies(of: account)[reply]?.files?.items == [photo])
        #expect(keeper.files(for: main) == nil)

        try await keeper.save(Self.text("Look"), for: main)
        keeper.keepFiles([file, photo], for: main)
        let selection = try #require(keeper.files(for: main))
        let listed = try await keeper.drafts(of: account)
        #expect(listed.count == 2)
        #expect(listed.first { $0.key == main }?.files === selection)
        #expect(listed.first { $0.key == reply }?.document == .empty)
        #expect(keeper.replies(of: account).count == 1)
        #expect(try await store.drafts(of: account).first?.files == nil)
        keeper.keepFiles([], for: reply)
        #expect(keeper.replies(of: account).isEmpty)
        #expect(try await keeper.drafts(of: account).count == 1)
        #expect(keeper.files(for: main)?.items == [file, photo])
        keeper.forgetSessionDrafts(of: account)
        #expect(keeper.files(for: main) == nil)
        #expect(try await keeper.draft(for: main).read == .saved(Self.text("Look")))
    }

    /// Three saved drafts, one of them taken by a send, and one the keeper holds because its save failed: the list has the
    /// held draft, then the two unsent ones, newest save first, with their threads.
    @Test func listsHeldAndSavedDraftsNewestFirstWithoutSends() async throws {
        let url = try TestScratch.newFolder(named: "draft-list").appending(path: "ui.sqlite")
        let clock = Mutex<Int64>(0)
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey()) {
            clock.withLock { value in
                value += 1
                return value
            }
        }
        let account = ComposerFixture.account
        let first = TimelineKey(account: account, room: ComposerFixture.room, thread: .main)
        let threaded = TimelineKey(account: account, room: try RoomId("!two:example.org"), thread: .thread(root: try EventId("$root")))
        let sending = TimelineKey(account: account, room: try RoomId("!three:example.org"), thread: .main)
        let held = TimelineKey(account: account, room: try RoomId("!four:example.org"), thread: .main)
        try await store.save(Self.text("first"), for: first)
        try await store.save(Self.text("in a thread"), for: threaded)
        try await store.markSending(Self.text("on its way"), as: TransactionId.generate(), for: sending)
        let keeper = DraftKeeper(store: FailingSaves(store: store)) { 100 }
        try? await keeper.save(Self.text("not saved yet"), for: held)

        let listed = try await keeper.drafts(of: account)

        #expect(listed.map(\.key) == [held, threaded, first])
        #expect(listed.map(\.document) == [Self.text("not saved yet"), Self.text("in a thread"), Self.text("first")])
        #expect(listed.map(\.savedAt) == [100, 2, 1])
    }

    @Test(arguments: [ThreadSelection.main, .thread(root: try! EventId("$thread"))])
    func aListedDraftCanResumeWithItsSelectionButNeverAfterSendingOrDeletion(_ thread: ThreadSelection) async throws {
        let url = try TestScratch.newFolder(named: "draft-resume").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let key = TimelineKey(account: account, room: ComposerFixture.room, thread: thread)
        let position = DraftEditingPosition(selection: NSRange(location: 2, length: 3), firstCharacter: 0, lineOffset: 0)
        let original = Self.text("Hand off")

        try await store.save(original, position: position, for: key)
        let keeper = DraftKeeper(store: store)

        #expect(keeper.listedDraft(for: key) == nil)
        _ = try await keeper.drafts(of: account)
        #expect(keeper.listedDraft(for: key)?.position == position)
        #expect(keeper.listedDraft(for: key)?.read == .saved(original))
        let next = Self.text("Hand off to Jules")
        try await keeper.save(next, for: key)
        #expect(keeper.listedDraft(for: key)?.read == .saved(next))
        try await keeper.markSending(next, as: TransactionId.generate(), for: key)
        #expect(keeper.listedDraft(for: key) == nil)
        _ = try await keeper.drafts(of: account)
        #expect(keeper.listedDraft(for: key) == nil)
        try await keeper.save(original, for: key)
        try await keeper.delete(key)
        #expect(keeper.listedDraft(for: key) == nil)
    }

    @Test func olderNotesInTheSidebarCanReopenWithoutAnEmptyEditor() async throws {
        let url = try TestScratch.newFolder(named: "draft-workday").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let notes = try (0..<9).map { index in
            TimelineKey(account: account, room: try RoomId("!project-\(index):example.org"), thread: .main)
        }
        let position = DraftEditingPosition(selection: NSRange(location: 2, length: 3), firstCharacter: 0, lineOffset: 0)
        for key in notes {
            try await store.save(Self.text("Meet at the pier"), position: position, for: key)
        }
        let keeper = DraftKeeper(store: store)
        _ = try await keeper.drafts(of: account)
        #expect(notes.allSatisfy { keeper.listedDraft(for: $0)?.position == position })
        keeper.forgetSessionDrafts(of: account)
        #expect(notes.allSatisfy { keeper.listedDraft(for: $0) == nil })
    }

    @Test func aPageOfLargeDraftsLeavesOlderWorkOnDiskAndAvailableToResume() async throws {
        let url = try TestScratch.newFolder(named: "draft-archive").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let article = Self.text(String(repeating: "x", count: ComposerLimits.draftCap - 128))
        for index in 0..<12 {
            let key = TimelineKey(account: account, room: try RoomId("!article-\(index):example.org"), thread: .main)
            try await store.save(article, for: key)
        }
        let keeper = DraftKeeper(store: store)
        let listed = try await keeper.drafts(of: account)
        #expect(listed.count == 12)
        let first = try #require(listed.first)
        let last = try #require(listed.last)
        #expect(keeper.listedDraft(for: first.key) != nil)
        #expect(keeper.listedDraft(for: last.key) == nil)
        #expect(try await keeper.draft(for: last.key).read == .saved(article))
    }

    @Test func aPreparedDraftBelongsToOneAccountAndExpiresOnChange() async throws {
        let url = try TestScratch.newFolder(named: "draft-return").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let keeper = DraftKeeper(store: store)
        let key = TimelineKey(account: ComposerFixture.account, room: ComposerFixture.room, thread: .main)
        let other = TimelineKey(account: try AccountKey("ca64b1de24d34bddae6750650522ac22"), room: key.room, thread: .main)
        let draft = Self.text("First copy")
        try await keeper.save(draft, for: key)
        let first = try #require(await keeper.opening(for: key))
        #expect(keeper.current(first, for: key)?.read == .saved(draft))
        #expect(keeper.current(first, for: other) == nil)
        try await keeper.save(Self.text("Revision"), for: key)
        #expect(keeper.current(first, for: key) == nil)
        let revised = try #require(await keeper.opening(for: key))
        try await keeper.delete(key)
        #expect(keeper.current(revised, for: key) == nil)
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
    func save(_ document: RichDocument, position: DraftEditingPosition? = nil, for key: TimelineKey) async throws(DraftStoreFailure) {
        throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "test")))
    }

    func draft(for key: TimelineKey) async throws(StoreFailure) -> PositionedDraftRead {
        try await store.draft(for: key)
    }

    /// Deletes the file's draft.
    func delete(_ key: TimelineKey) async throws(StoreFailure) {
        try await store.delete(key)
    }

    func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing] {
        try await store.drafts(of: account)
    }
}
