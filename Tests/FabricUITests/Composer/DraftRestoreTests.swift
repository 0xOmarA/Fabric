import FabricCore
import FabricRichText
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Settings › Storage's Recover Drafts into the live `ui.sqlite` (ES 1.8.14): a draft salvaged from a damaged copy goes
/// back sealed under its account, room and thread when the account's key opens it, never over a newer draft.
@Suite(.serialized, .scratchDirectory)
struct DraftRestoreTests {
    /// A sealing key of fixed bytes.
    struct FixedKey: SealingKeyProvider {
        /// The key's byte.
        let byte: UInt8

        /// The key.
        func currentSealingKey() -> SealingKeyRead {
            .available(try! SealingKey(SecretBytes(Array(repeating: byte, count: 32))))
        }
    }

    /// A draft salvaged from the damaged copy reads back from the live store once restored.
    @Test func salvagedDraftReadsBackFromTheLiveStore() async throws {
        // Arrange
        let damaged = try TestScratch.newFolder(named: "damaged").appending(path: "ui.sqlite.corrupt-1")
        let live = try TestScratch.newFolder(named: "live").appending(path: "ui.sqlite")
        let document = RichDocument(blocks: [.paragraph([.text("half-written reply")])])
        try await DraftStore.open(damaged, sealing: FixedKey(byte: 7)).save(document, for: ComposerFixture.draftKey)
        let salvage = try await Self.salvage(damaged)
        let store = try await DraftStore.open(live, sealing: FixedKey(byte: 7))

        // Act
        let outcome = await store.restore(try #require(salvage.drafts.first))
        let read = try await store.draft(for: ComposerFixture.draftKey)

        // Assert
        #expect(outcome == .restored)
        #expect(read == .saved(document))
    }

    /// A draft the account's current key does not open is reported as such and nothing is stored.
    @Test func draftSealedWithAnotherKeyIsNotStored() async throws {
        // Arrange
        let damaged = try TestScratch.newFolder(named: "damaged").appending(path: "ui.sqlite.corrupt-1")
        let live = try TestScratch.newFolder(named: "live").appending(path: "ui.sqlite")
        try await DraftStore.open(damaged, sealing: FixedKey(byte: 7)).save(RichDocument(blocks: [.paragraph([.text("old")])]), for: ComposerFixture.draftKey)
        let salvage = try await Self.salvage(damaged)
        let store = try await DraftStore.open(live, sealing: FixedKey(byte: 9))

        // Act
        let outcome = await store.restore(try #require(salvage.drafts.first))
        let read = try await store.draft(for: ComposerFixture.draftKey)

        // Assert
        #expect(outcome == .couldNotUnseal)
        #expect(read == DraftRead.none)
    }

    /// A draft written since the file was recreated is newer and stays; the salvaged one is not stored over it.
    @Test func newerLiveDraftIsNotReplaced() async throws {
        // Arrange
        let damaged = try TestScratch.newFolder(named: "damaged").appending(path: "ui.sqlite.corrupt-1")
        let live = try TestScratch.newFolder(named: "live").appending(path: "ui.sqlite")
        try await DraftStore.open(damaged, sealing: FixedKey(byte: 7)).save(RichDocument(blocks: [.paragraph([.text("old")])]), for: ComposerFixture.draftKey)
        let salvage = try await Self.salvage(damaged)
        let store = try await DraftStore.open(live, sealing: FixedKey(byte: 7))
        let newer = RichDocument(blocks: [.paragraph([.text("newer")])])
        try await store.save(newer, for: ComposerFixture.draftKey)

        // Act
        let outcome = await store.restore(try #require(salvage.drafts.first))
        let read = try await store.draft(for: ComposerFixture.draftKey)

        // Assert
        #expect(outcome == .couldNotStore)
        #expect(read == .saved(newer))
    }

    /// The drafts the storage pane reads out of `file`.
    private static func salvage(_ file: URL) async throws -> DraftSalvage {
        let access = FileDamagedUIStateAccess(root: file.deletingLastPathComponent())
        return try await access.salvageDrafts(from: DamagedUIFile(url: file, name: file.lastPathComponent, byteCount: 0))
    }
}
