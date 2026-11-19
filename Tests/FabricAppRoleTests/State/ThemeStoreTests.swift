import FabricAppRole
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The themes module of `ui.sqlite` (DESIGN.md 2.7.6): the themes brought in on this Mac and the one chosen, kept across
/// launches, and a file written before the module existed opening with it, its selection kept.
@Suite(.scratchDirectory)
struct ThemeStoreTests {
    /// A theme kept and chosen by one launch is read by the next, in the order the themes were brought in; removing the
    /// chosen theme leaves Aubergine chosen; choosing Aubergine forgets the choice and keeps the themes.
    @Test func themesAndTheChoiceSurviveReopeningAndRemoval() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "ui-themes"))
        let writing = try await UIStateFile.open(paths)
        let store = ThemeStore(database: writing.database)

        // Act
        let first = try await store.add(file: "first file")
        let second = try await store.add(file: "second file")
        try await store.choose(second)
        let reopened = try await ThemeStore(database: UIStateFile.open(paths).database).contents()
        try await store.choose(nil)
        let builtIn = try await store.contents()
        try await store.choose(first)
        try await store.remove(first)
        let afterRemoval = try await store.contents()

        // Assert
        #expect(reopened == StoredThemes(themes: [StoredTheme(id: first, file: "first file"), StoredTheme(id: second, file: "second file")], chosen: second))
        #expect(builtIn.chosen == nil && builtIn.themes.count == 2)
        #expect(afterRemoval == StoredThemes(themes: [StoredTheme(id: second, file: "second file")], chosen: nil))
    }

    /// A `ui.sqlite` written before the themes module (drafts and selection only) opens as it was, not recreated: its
    /// selection is kept, it lists no theme and Aubergine is chosen, and a theme kept in it is read after reopening.
    @Test func aFileFromBeforeThemesGainsTheModuleAndKeepsItsSelection() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "ui-before-themes"))
        let account = try AccountKey("ffeeddccbbaa99887766554433221100")
        let room = try RoomId("!kept:fabric.test")
        let before = try SchemaModuleSet([DraftModule.self, SelectionModule.self])
        guard case .opened(let old) = try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: before, profile: .app, sealing: .perRowKeys) else {
            Issue.record("the file from before themes was not created as new")
            return
        }
        try await SelectionStore(database: old).select(room, of: account)

        // Act
        let upgraded = try await UIStateFile.open(paths)
        let selection = try await SelectionStore(database: upgraded.database).selection()
        let themes = try await ThemeStore(database: upgraded.database).contents()
        let id = try await ThemeStore(database: upgraded.database).add(file: "kept file")
        try await ThemeStore(database: upgraded.database).choose(id)
        let reopened = try await ThemeStore(database: UIStateFile.open(paths).database).contents()

        // Assert
        #expect(upgraded.opening == .opened)
        #expect(selection == .room(account, room))
        #expect(themes == .none)
        #expect(reopened == StoredThemes(themes: [StoredTheme(id: id, file: "kept file")], chosen: id))
    }
}
