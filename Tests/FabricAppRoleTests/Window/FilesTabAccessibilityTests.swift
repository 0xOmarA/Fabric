import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricPlatform
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The Files tab's grid as an assistive client reads it (DESIGN.md 3.13.8), in the production window, with the app told
/// a screen reader is there (`AXEnhancedUserInterface` on the application, as VoiceOver and the real-app checks' in-app
/// driver set it): every file of a tab longer than the card is reachable and named in the shown order, not only the
/// tiles the grid has laid out, and a file below the fold is opened by VoiceOver's press, which scrolls it into view.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabAccessibilityTests {
    /// Forty photos, more than the card shows: the grid's element lists all forty by their spoken names in the shown
    /// order, the last of them not loaded by the grid; its press scrolls to it, selects it and opens it in the media
    /// viewer (DESIGN.md C71), never Quick Look; its menu actions are offered as the loaded tiles' are. The names are read as the walk
    /// finds them: after the press scrolls, the grid reuses the tiles on screen for other files.
    @Test func everyFileIsReachableAndNamedAndTheLastOneOpens() async throws {
        // Arrange
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let window = open.window
        let application = try #require(AccessibilityElement(NSApplication.shared))
        let announced = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        _ = await open.scene.rest()
        let shown = tab.shownEntries
        let last = try #require(shown.last)
        let lastWasLoaded = tab.itemView(of: last.id) != nil

        // Act
        let shell = try #require(window.window)
        let reached = Self.find(in: shell) { $0.object === tab.gridArea }
        let grid = try #require(AccessibilityElement(tab.gridArea))
        let items = grid.children.filter { $0.role == "AXButton" }
        let labels = items.map(\.label)
        let lastItem = items.last
        let offered = lastItem?.actions ?? []
        let pressed = lastItem?.perform("AXPress") ?? false
        await open.scene.settle { MediaViewer.showing(in: window.window) != nil }
        let viewer = MediaViewer.showing(in: window.window)
        let opened = (viewer?.sequence.current.id, window.statistics.quickLookSeries.isEmpty)
        viewer?.close()
        let selected = tab.grid.selectionIndexPaths.first?.item
        let lastLoaded = tab.itemView(of: last.id).map { view in
            tab.grid.visibleRect.intersects(view.convert(view.bounds, to: tab.grid))
        }
        await open.close()

        // Assert
        #expect(announced)
        #expect(reached != nil && grid.label == L10n.headerTabFiles(), "the grid is not reached as \(L10n.headerTabFiles()): \(grid.role)")
        #expect(shown.count == 40)
        #expect(!lastWasLoaded, "the tab fits every tile, so nothing is off screen")
        #expect(labels == shown.map(\.spokenDescription), "\(labels)")
        #expect(offered.contains("AXPress") && offered.contains { $0.hasPrefix("Name:\(FilesMenuAction.save.name)\n") }, "\(offered)")
        #expect(pressed)
        #expect(opened.0 == last.id && opened.1)
        #expect(selected == shown.count - 1)
        #expect(lastLoaded == true)
    }

    /// Forty photos, the grid holding the keyboard focus: ↓ from the first tile, again and again until the selection
    /// stops at the last row, keeps the selected tile on screen after every press, so a keyboard user never selects a
    /// file they cannot see, and its bar shows.
    @Test func theArrowKeysKeepTheSelectedFileOnScreen() async throws {
        // Arrange
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let window = try #require(open.window.window as? ShellWindow)
        let down = try #require(WindowFocusOrderTests.key(.downArrow, in: window))
        tab.grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
        window.makeFirstResponder(tab.grid)
        _ = await open.scene.rest()
        var offScreen: [Int] = []
        var last = 0

        // Act
        for _ in 0..<tab.shownEntries.count {
            window.sendEvent(down)
            _ = await open.scene.rest()
            tab.view.layoutSubtreeIfNeeded()
            guard let selected = tab.grid.selectionIndexPaths.first?.item else {
                break
            }
            let id = tab.shownEntries[selected].id
            let shown = tab.itemView(of: id).map { view in tab.grid.visibleRect.contains(view.convert(view.bounds, to: tab.grid)) } ?? false
            if !shown {
                offScreen.append(selected)
            }
            if selected == last {
                break
            }
            last = selected
        }
        let lit = tab.litItems
        let lastID = tab.shownEntries[last].id
        await open.close()

        // Assert
        #expect(last > 20, "the selection stopped at \(last)")
        #expect(offScreen.isEmpty, "selected off screen: \(offScreen)")
        #expect(lit == [lastID])
    }

    /// The first element of `window`, as a client walks it, that `matches`.
    static func find(in window: NSWindow, _ matches: (AccessibilityElement) -> Bool) -> AccessibilityElement? {
        SwiftUIFormsAccessibilityTests.find(in: window, matches)
    }
}
