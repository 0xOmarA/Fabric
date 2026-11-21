import AppKit
import FabricAppRole
import FabricPlatform
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Help › Export Logs… (ES 1.11, PN 1.14) in the composed window: the menu item reaches the window's command handler
/// whatever has focus, presents the sheet with the export form, and the exporter writes the file the save panel chose.
@MainActor
@Suite(.serialized, .scratchDirectory)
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
        sheet.model.begin(chooser: scene.parts.chooser, on: nil)
        await scene.settled { await sheet.model.settled() }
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

    /// The reporting command reveals only the confirmed saved file and dismisses the sheet.
    @Test func reportAProblemRevealsTheSavedFile() async throws {
        // Arrange
        let scene = try AppScene()
        let window = MainWindowController(parts: scene.parts)
        let report = try #require(window.menuBar.helpMenu?.items.first { $0.action == FabricMenuAction.reportProblem.selector })
        let unanswered = Self.items(of: window.menuBar.menu).filter { $0.action == FabricMenuAction.toggleShowTimes.selector }

        // Act
        let delivered = window.router.perform(.toggleShowTimes, sender: nil)
        let presentedByUnanswered = window.statistics.exportSheetsPresented
        window.router.perform(.reportProblem, sender: report)
        let sheet = try #require(window.exportSheet)
        let beforeSave = scene.links.revealed
        sheet.model.begin(chooser: scene.parts.chooser, on: nil)
        await scene.settled { await sheet.model.settled() }

        // Assert
        #expect(unanswered.isEmpty)
        #expect(delivered == .noResponder)
        #expect(presentedByUnanswered == 0)
        #expect(sheet.title == LogExportCopy.reportTitle)
        #expect(beforeSave.isEmpty && scene.exports.destinations == [scene.exportFile])
        #expect(scene.links.revealed == [scene.exportFile])
        #expect(scene.links.links.isEmpty && scene.links.files.isEmpty)
        #expect(window.exportSheet == nil)
        #expect(window.statistics.exportSheetsPresented == 1)
    }

    /// Every item of `menu` and its submenus.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map { items(of: $0) } ?? []) }
    }
}
