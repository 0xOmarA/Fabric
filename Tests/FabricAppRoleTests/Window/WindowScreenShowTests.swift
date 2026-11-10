import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The app's windows reach the screen placed on the display the run asks for (`WindowScreenPlacement`): with
/// `FABRIC_WINDOW_SCREEN=builtin` and the Mac's built-in display to the right of the external one, a window that would
/// open on the external display already has its built-in frame when it is asked to show. A window ordered front while
/// Fabric is not the active app becomes neither key nor main, so nothing else would move it before it showed on the
/// external display. The account's windows (View Source, a gallery, the media viewers) open through the account's
/// scope; Settings and Help through the window's presentation (`SurfacePresentation.orderFront`, whose on-screen half
/// places). The scope's windows here are recorders that note their frame when asked to show and never reach the window
/// server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowScreenShowTests {
    /// The account the windows belong to.
    static let account = try! AccountKey("cccccccccccccccccccccccccccccccc")
    /// The external display, primary: 2560 x 1440 pt with a 25 pt menu bar.
    static let external = PlacementScreen(
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), isBuiltin: false)
    /// The built-in display to its right: 1512 x 982 pt with a 33 pt menu bar and a 60 pt Dock at its foot.
    static let builtin = PlacementScreen(
        frame: CGRect(x: 2560, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 2560, y: 60, width: 1512, height: 889), isBuiltin: true)
    /// A window's frame centred on the external display.
    static let onExternal = CGRect(x: 880, y: 400, width: 800, height: 615)
    /// The same window moved to the built-in display, still centred.
    static let onBuiltin = CGRect(x: 2916, y: 197, width: 800, height: 615)

    /// A scope showing on screen over a run that asks for the built-in display beside the external one.
    static func scope() -> AccountUIScope {
        let screens = [external, builtin]
        let placement = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        return AccountUIScope(account: account, prompts: ScriptedPrompts(), presentation: .onScreen, tasks: ModelTasks(), screen: placement)
    }

    /// A recorder of a borderless window centred on the external display.
    static func controller() -> ShownFrameRecorder {
        let window = NSWindow(contentRect: onExternal, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return ShownFrameRecorder(window: window)
    }

    /// A View Source window and a gallery the account's scope opens are on the built-in display when they are asked to
    /// show, and so is the gallery opened again after it was left on the external display.
    @Test func windowsTheAccountsScopeOpensArePlacedBeforeTheyShow() throws {
        // Arrange
        let scope = Self.scope()
        let source = Self.controller()
        let gallery = Self.controller()

        // Act
        let opened = (scope.open(source, as: .sourceWindow), scope.open(gallery, as: .gallery))
        gallery.window?.setFrame(Self.onExternal, display: false)
        scope.reopen(gallery)

        // Assert
        #expect(opened.0 != nil && opened.1 != nil)
        #expect(source.shownAt == [Self.onBuiltin])
        #expect(gallery.shownAt == [Self.onBuiltin, Self.onBuiltin])
    }

    /// Settings and Help show through the window's presentation, which places them before they show on screen: off
    /// screen it records each of them shown.
    @Test func settingsAndHelpShowThroughTheWindowsPresentation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            await open.close()
            return
        }

        // Act
        open.window.openSettings(.notifications)
        open.window.perform(.help)
        let shown = (settings: surfaces.isVisible(.settings), help: surfaces.isVisible(.help))
        let opened = (settings: open.window.statistics.settingsOpened, help: open.window.statistics.helpOpened)
        await open.close()

        // Assert
        #expect(opened.settings == 1 && opened.help == 1)
        #expect(shown.settings)
        #expect(shown.help)
    }
}

/// A window controller that records its window's frame each time it is asked to show it, and never shows it.
final class ShownFrameRecorder: NSWindowController {
    /// The window's frame at each show, oldest first.
    private(set) var shownAt: [CGRect] = []

    /// Records the frame instead of showing the window.
    override func showWindow(_ sender: Any?) {
        shownAt.append(window?.frame ?? .null)
    }
}
