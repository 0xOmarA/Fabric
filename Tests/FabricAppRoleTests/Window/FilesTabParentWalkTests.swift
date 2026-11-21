import AppKit
import FabricAppRole
import FabricComponents
import FabricPlatform
import FabricTestScratchTesting
import FabricUI
import Testing

/// Every file of the Files tab names as its parent the "Files" group that lists it, and is among that group's children
/// (row K6: VoiceOver's move up goes to the parent an element names; the tiles on screen named the collection view
/// instead, which lists no tile to an assistive client). Walked both ways, from the group down, with forty photos, so
/// tiles on screen and files below the fold are both checked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabParentWalkTests {
    @Test func everyFileNamesTheGroupThatListsIt() async throws {
        // Arrange
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let application = try #require(AccessibilityElement(NSApplication.shared))
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        _ = await open.scene.rest()
        let grid = try #require(AccessibilityElement(tab.gridArea))

        // Act
        let files = grid.children
        let loaded = tab.shownEntries.filter { tab.itemView(of: $0.id) != nil }.count
        let strays = files.compactMap { file -> String? in
            guard let named = file.parent, named.same(as: grid) else {
                return "\(file.role) “\(file.label)” names \(file.parent.map { "\($0.role) \($0.object.className)" } ?? "no parent")"
            }
            return named.children.contains(where: { $0.same(as: file) }) ? nil : "\(file.role) “\(file.label)” is not among the group's children"
        }
        await open.close()

        // Assert
        #expect(files.count == 40 && loaded > 0 && loaded < 40, "\(files.count) files, \(loaded) loaded")
        #expect(strays.isEmpty, "\(strays.count) strays: \(strays.prefix(4).joined(separator: "; "))")
    }
}
