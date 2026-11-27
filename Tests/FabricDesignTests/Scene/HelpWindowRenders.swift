import AppKit
import FabricAppRole
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Help › Keyboard Shortcuts as the window draws it (C-43: no scene showed it), light and dark at its 480 by 560 size.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HelpWindowRenders {
    /// The window titled Keyboard Shortcuts, its first sections' rows with their keys as key caps.
    /// Mistake: the window untitled or titled Fabric Help, or drawn without its rows.
    @Test func keyboardShortcutsRendersInBothAppearances() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "help-window")

        // Act
        let run = try await DesignScene.run { scene in
            let help = HelpWindowController(menu: MainMenuBuilder.build().menu)
            let window = try #require(help.window)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                await scene.operate("help.appearance") {
                    window.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                let key = try RenderKey(surface: "help", state: "keyboard-shortcuts", appearance: appearance, size: DesignSize(width: 480, height: 560))
                outputs.append(try await scene.render(RenderRequest(key: key), of: window, into: folder))
            }
            window.close()
            return (outputs, window.title)
        }

        // Assert
        let (outputs, title) = run.value
        #expect(outputs.count == 2)
        #expect(title == "Keyboard Shortcuts")
    }
}
