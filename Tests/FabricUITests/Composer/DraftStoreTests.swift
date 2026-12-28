import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The composer's drafts in `ui.sqlite` (ES 1.8.6 rule 8, 1.8.14): sealed, keyed by room and thread, capped.
@Suite(.serialized, .scratchDirectory)
struct DraftStoreTests {
    @Test func answerOnlyPollSurvivesReopeningInItsSealedDraft() async throws {
        let file = try TestScratch.newFolder(named: "poll").appending(path: "ui.sqlite")
        let key = SwitchableKey()
        let store = try await DraftStore.open(file, sealing: key)
        var poll = ComposerPollDraft()
        poll.setChoice(0, "محطة المتحف")
        poll.setChoice(2, "Studio B, east --> 🎨")
        poll.disclosure = .undisclosed
        poll.allowsMultiple = true
        let position = DraftEditingPosition.including([], poll: poll)
        let target = ComposerFixture.draftKey
        try await store.save(.empty, position: position, for: target)
        let reopened = try await DraftStore.open(file, sealing: key)
        let draft = try await reopened.draft(for: target)
        let listed = try await reopened.drafts(of: target.account)
        #expect(draft.read == .saved(.empty))
        #expect(draft.position == position)
        #expect(listed.first?.poll == poll)
        key.set(unlocked: false)
        #expect(try await reopened.drafts(of: target.account).isEmpty)
    }

    /// A sealing key that the test can lock.
    final class SwitchableKey: SealingKeyProvider {
        /// Whether the key is available.
        private let unlocked = Mutex(true)
        /// The key: 32 fixed bytes.
        private let key = try! SealingKey(SecretBytes(Array(repeating: 7, count: 32)))

        /// Locks or unlocks the key.
        func set(unlocked value: Bool) {
            unlocked.withLock { $0 = value }
        }

        /// The key, or locked.
        func currentSealingKey() -> SealingKeyRead {
            unlocked.withLock { $0 } ? .available(key) : .unavailable(.locked)
        }
    }

    /// Editing after a detour must be equivalent to staying in the composer, down to spaces and tabs.
    @Test func openingADraftPreservesWhatWasTyped() async throws {
        let url = try TestScratch.newFolder(named: "drafts").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: SwitchableKey())
        let document = RichDocument(blocks: [
            .paragraph([.text("  run\t\t./check  &nbsp; \u{00A0}"), .lineBreak, .text("\t at ")]),
            .quote([.paragraph([.styled(.bold, [.text("  @room ")]), .text("https://example.org\t")])]),
        ])
        let key = ComposerFixture.draftKey
        try await store.save(document, for: key)
        #expect(try await store.draft(for: key).read == .saved(document))
        #expect(try await store.drafts(of: key.account).map(\.document) == [document])
    }

    /// A formatted draft with a pill reads back equal from a reopened file, per room and thread, and none is
    /// reported for another thread; the stored bytes do not contain the text.
    @Test func draftReadsBackSealedPerRoomAndThread() async throws {
        let url = try TestScratch.newFolder(named: "drafts").appending(path: "ui.sqlite")
        let key = SwitchableKey()
        let document = RichDocument(blocks: [.paragraph([.text("secret plan "), .styled(.bold, [.text("now")]), .text(" "), .mention(.user(ComposerFixture.alice), [.text("Alice")])])])
        let thread = TimelineKey(account: ComposerFixture.account, room: ComposerFixture.room, thread: .thread(root: try EventId("$root")))
        let first = try await DraftStore.open(url, sealing: key)
        try await first.save(document, for: ComposerFixture.draftKey)

        let reopened = try await DraftStore.open(url, sealing: key)
        let main = try await reopened.draft(for: ComposerFixture.draftKey).read
        let other = try await reopened.draft(for: thread).read
        let bytes = try Data(contentsOf: url) + ((try? Data(contentsOf: URL(filePath: url.path() + "-wal"))) ?? Data())

        #expect(main == .saved(document))
        #expect(other == DraftRead.none)
        #expect(bytes.range(of: Data("secret plan".utf8)) == nil)
    }

    /// Saving an empty document deletes the draft; a draft above 256 KiB is refused and the previous one stays.
    @Test func emptyDeletesAndOversizedKeepsThePrevious() async throws {
        let url = try TestScratch.newFolder(named: "drafts").appending(path: "ui.sqlite")
        let store = try await DraftStore.open(url, sealing: SwitchableKey())
        let small = RichDocument(blocks: [.paragraph([.text("keep")])])
        let huge = RichDocument(blocks: [.paragraph([.text(String(repeating: "y", count: ComposerLimits.draftCap + 1))])])
        try await store.save(small, for: ComposerFixture.draftKey)

        var refused: DraftStoreFailure?
        do {
            try await store.save(huge, for: ComposerFixture.draftKey)
        } catch {
            refused = error
        }
        let afterRefusal = try await store.draft(for: ComposerFixture.draftKey).read
        try await store.save(.empty, for: ComposerFixture.draftKey)
        let afterEmpty = try await store.draft(for: ComposerFixture.draftKey).read

        #expect(refused == .tooLarge(bytes: ComposerLimits.draftCap + 1))
        #expect(afterRefusal == .saved(small))
        #expect(afterEmpty == DraftRead.none)
    }

    /// With the sealing key locked, a save writes nothing and a read fails instead of reporting no draft (C29).
    @Test func lockedKeyWritesNothingAndNeverReadsAsAbsent() async throws {
        let url = try TestScratch.newFolder(named: "drafts").appending(path: "ui.sqlite")
        let key = SwitchableKey()
        let store = try await DraftStore.open(url, sealing: key)
        let first = RichDocument(blocks: [.paragraph([.text("first")])])
        try await store.save(first, for: ComposerFixture.draftKey)
        key.set(unlocked: false)

        var saveFailure: DraftStoreFailure?
        do {
            try await store.save(RichDocument(blocks: [.paragraph([.text("second")])]), for: ComposerFixture.draftKey)
        } catch {
            saveFailure = error
        }
        var readFailure: StoreFailure?
        do {
            _ = try await store.draft(for: ComposerFixture.draftKey).read
        } catch {
            readFailure = error
        }
        key.set(unlocked: true)
        let afterUnlock = try await store.draft(for: ComposerFixture.draftKey).read

        #expect(saveFailure == .storage(.sealingKeyUnavailable(.locked)))
        #expect(readFailure == .sealingKeyUnavailable(.locked))
        #expect(afterUnlock == .saved(first))
    }
}
