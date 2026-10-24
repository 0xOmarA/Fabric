import AppKit
import FabricAppRole
import FabricPlatform
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Help › Export Logs… (ES 1.11, PN 1.14) in the composed window: the menu item reaches the window's command handler
/// whatever has focus, presents the sheet with the export form, and the exporter writes the file the save panel chose.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct ExportLogsMenuTests {
    /// The Help menu's Export Logs… item carries the `exportLogs` command, is enabled through the window's responder,
    /// and performing it presents the sheet; exporting from the sheet writes the chosen file; closing it dismisses it.
    @Test func exportLogsMenuItemPresentsTheSheetAndWritesTheChosenFile() async throws {
        // Arrange
        let scene = try AppScene()
        let window = MainWindowController(parts: scene.parts)
        window.present()
        let item = try #require(window.menuBar.helpMenu?.items.first { $0.action == FabricMenuAction.exportLogs.selector })

        // Act
        let enabled = window.router.validateMenuItem(item)
        window.router.perform(.exportLogs, sender: item)
        let sheet = try #require(window.exportSheet)
        sheet.model.begin(chooser: scene.parts.chooser)
        await scene.settle { if case .finished = sheet.model.state { true } else { false } }
        let written = try String(contentsOf: scene.exportFile, encoding: .utf8)
        sheet.closeSheet(nil)

        // Assert
        #expect(enabled)
        #expect(window.router.responds(to: item.action))
        #expect(written == "exported\n")
        #expect(scene.exports.destinations == [scene.exportFile])
        #expect(window.exportSheet == nil)
        #expect(window.statistics.exportSheetsPresented == 1)
    }

    /// Report a Problem opens the same export sheet; an item no responder answers yet (Create Space…, W14.10's) is
    /// disabled and does nothing when performed.
    @Test func reportAProblemExportsAndUnansweredItemsAreDisabled() async throws {
        // Arrange
        let scene = try AppScene()
        let window = MainWindowController(parts: scene.parts)
        let report = try #require(window.menuBar.helpMenu?.items.first { $0.action == FabricMenuAction.reportProblem.selector })
        let createSpace = try #require(Self.items(of: window.menuBar.menu).first { $0.action == FabricMenuAction.createSpace.selector })

        // Act
        let delivered = window.router.perform(.createSpace, sender: createSpace)
        let presentedByUnanswered = window.statistics.exportSheetsPresented
        window.router.perform(.reportProblem, sender: report)

        // Assert
        #expect(window.router.validateMenuItem(createSpace) == false)
        #expect(window.router.responds(to: createSpace.action) == false)
        #expect(delivered == .noResponder)
        #expect(presentedByUnanswered == 0)
        #expect(window.exportSheet != nil)
        #expect(window.statistics.exportSheetsPresented == 1)
    }

    /// Every item of `menu` and its submenus.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map { items(of: $0) } ?? []) }
    }
}
