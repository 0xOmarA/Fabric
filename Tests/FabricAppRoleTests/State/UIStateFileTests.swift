import FabricAppRole
import FabricCore
import FabricRichText
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// `ui.sqlite` as the app's composition root opens it (ES 1.8.14): the drafts and selection modules in one file, the
/// selection kept across launches, and a damaged file renamed aside and recreated with defaults.
@Suite(.scratchDirectory)
struct UIStateFileTests {
    /// The selection written by one launch is read by the next; a second write replaces it; clearing leaves no
    /// selection, which the first frame reads as "no room selected".
    @Test func selectionSurvivesReopeningAndIsReplacedAndCleared() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "ui-state"))
        let account = try AccountKey("ffeeddccbbaa99887766554433221100")
        let first = try RoomId("!first:fabric.test")
        let second = try RoomId("!second:fabric.test")
        let writing = try await UIStateFile.open(paths, sealing: ShownAccountSealing())

        // Act
        try await SelectionStore(database: writing.database).select(first, of: account)
        let reopened = try await UIStateFile.open(paths, sealing: ShownAccountSealing())
        let afterFirst = try await SelectionStore(database: reopened.database).selection()
        try await SelectionStore(database: reopened.database).select(second, of: account)
        let afterSecond = try await SelectionStore(database: reopened.database).selection()
        try await SelectionStore(database: reopened.database).clear()
        let afterClear = try await SelectionStore(database: reopened.database).selection()

        // Assert
        #expect(writing.opening == .opened)
        #expect(afterFirst == .room(account, first))
        #expect(afterSecond == .room(account, second))
        #expect(afterClear == .none)
    }

    /// A damaged `ui.sqlite` is renamed aside and recreated empty (CorruptionPolicy.recreate): the next launch starts
    /// with no selection and the damaged bytes are kept beside it, never deleted.
    @Test func damagedFileIsRenamedAsideAndRecreatedWithDefaults() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "ui-state"))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: paths.uiStore)

        // Act
        let state = try await UIStateFile.open(paths, sealing: ShownAccountSealing())
        let selection = try await SelectionStore(database: state.database).selection()
        let aside = try FileManager.default.contentsOfDirectory(atPath: paths.root.path(percentEncoded: false)).filter { $0.hasPrefix("ui.sqlite.corrupt") }

        // Assert
        #expect(state.opening == .recreated)
        #expect(selection == .none)
        #expect(aside.count == 1)
    }

    /// Drafts are sealed with the shown account's key: with no account shown a draft is refused with nothing written,
    /// and once an account's key is shown the draft is saved and read back.
    @Test func draftsNeedTheShownAccountsSealingKey() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "ui-state"))
        let sealing = ShownAccountSealing()
        let state = try await UIStateFile.open(paths, sealing: sealing)
        let drafts = DraftStore(database: state.database)
        let key = DraftKey(account: try AccountKey("ffeeddccbbaa99887766554433221100"), room: try RoomId("!draft:fabric.test"), thread: .main)
        let document = RichContent.document(html: "kept <b>draft</b>")

        // Act
        let refused: Bool
        do {
            try await drafts.save(document, for: key)
            refused = false
        } catch {
            refused = true
        }
        let afterRefusal = try? await drafts.draft(for: key)
        sealing.show(FixedSealing(), of: key.account)
        try await drafts.save(document, for: key)
        let saved = try await drafts.draft(for: key)

        // Assert
        #expect(refused)
        #expect(afterRefusal == DraftRead.none)
        #expect(saved == .saved(document))
    }
}

/// A sealing key that is always available.
struct FixedSealing: SealingKeyProvider {
    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(try! SealingKey(SecretBytes(Array(repeating: 0x42, count: 32))))
    }
}
