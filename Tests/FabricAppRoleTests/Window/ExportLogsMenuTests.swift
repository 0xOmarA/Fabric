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
        let menu = MainMenuBuilder.build()
        let item = try #require(menu.helpMenu.items.first { MenuCommandResponder.command(of: $0) == .exportLogs })
        let responder = try #require(window.commands)

        // Act
        let enabled = responder.validateMenuItem(item)
        responder.performFabricCommand(item)
        let sheet = try #require(window.exportSheet)
        sheet.model.begin(chooser: scene.parts.chooser)
        await scene.settle { if case .finished = sheet.model.state { true } else { false } }
        let written = try String(contentsOf: scene.exportFile, encoding: .utf8)
        sheet.closeSheet(nil)

        // Assert
        #expect(enabled)
        #expect(item.action == #selector(MenuCommandResponder.performFabricCommand(_:)))
        #expect(written == "exported\n")
        #expect(scene.exports.destinations == [scene.exportFile])
        #expect(window.exportSheet == nil)
        #expect(window.statistics.exportSheetsPresented == 1)
    }

    /// Report a Problem opens the same export sheet; a command this window does not offer yet is disabled and does
    /// nothing when performed.
    @Test func reportAProblemExportsAndUnofferedCommandsAreDisabled() async throws {
        // Arrange
        let scene = try AppScene()
        let window = MainWindowController(parts: scene.parts)
        let menu = MainMenuBuilder.build()
        let report = try #require(menu.helpMenu.items.first { MenuCommandResponder.command(of: $0) == .reportProblem })
        let quickSwitcher = try #require(Self.items(of: menu.menu).first { MenuCommandResponder.command(of: $0) == .quickSwitcher })
        let responder = try #require(window.commands)

        // Act
        responder.performFabricCommand(quickSwitcher)
        let presentedByUnoffered = window.statistics.exportSheetsPresented
        responder.performFabricCommand(report)

        // Assert
        #expect(responder.validateMenuItem(quickSwitcher) == false)
        #expect(presentedByUnoffered == 0)
        #expect(window.exportSheet != nil)
        #expect(window.statistics.exportSheetsPresented == 1)
    }

    /// Every item of `menu` and its submenus.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map { items(of: $0) } ?? []) }
    }
}
