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
    /// Displays as `external` and `builtin`, far from any display a Mac has, for the tests that run AppKit's own show
    /// paths over a window that never reaches the window server: had one reached it, it would show on no display.
    static let farExternal = PlacementScreen(
        frame: CGRect(x: -60000, y: -60000, width: 2560, height: 1440), visibleFrame: CGRect(x: -60000, y: -60000, width: 2560, height: 1415),
        isBuiltin: false)
    /// The far built-in display, to the far external display's right.
    static let farBuiltin = PlacementScreen(
        frame: CGRect(x: -57440, y: -60000, width: 1512, height: 982), visibleFrame: CGRect(x: -57440, y: -59940, width: 1512, height: 889),
        isBuiltin: true)
    /// `onExternal` on the far external display.
    static let farOnExternal = CGRect(x: -59120, y: -59600, width: 800, height: 615)
    /// `onBuiltin` on the far built-in display.
    static let farOnBuiltin = CGRect(x: -57084, y: -59803, width: 800, height: 615)

    /// A placement for a run that asks for the built-in display, over the far displays.
    static func farPlacement() -> WindowScreenPlacement {
        let screens = [farExternal, farBuiltin]
        return WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
    }

    /// A recorder window at `frame` that `center()` puts centred on the far external display, as AppKit centres a window
    /// on the main display.
    static func recorder(at frame: CGRect = farOnExternal) -> OrderRecordingWindow {
        let window = OrderRecordingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.centredFrame = farOnExternal
        return window
    }

    /// The main window of `scene`'s parts, on screen over the far displays, with `window` in place of its own, centred on
    /// the far external display (taking the window's content sizes it to the content, so its frame is set after).
    static func mainWindow(of scene: AppScene, showing window: OrderRecordingWindow) -> MainWindowController {
        var parts = scene.parts
        parts.presentation = .onScreen
        parts.screen = farPlacement()
        let controller = MainWindowController(parts: parts)
        controller.window = window
        window.setFrame(farOnExternal, display: false)
        return controller
    }

    /// A form or the verification window the account's scope opens (`AccountUIScope.open(_:as:closed:)`) is centred
    /// where AppKit centres it, then moved to the built-in display, before it is ordered front.
    @Test func windowTheAccountsScopeOpensIsCentredOnTheBuiltInDisplayBeforeItShows() {
        // Arrange
        let scope = AccountUIScope(
            account: Self.account, prompts: ScriptedPrompts(), presentation: .onScreen, tasks: ModelTasks(), screen: Self.farPlacement())
        let form = Self.recorder(at: CGRect(x: -59900, y: -59900, width: 800, height: 615))
        let verification = Self.recorder(at: CGRect(x: -59900, y: -59900, width: 800, height: 615))

        // Act
        let opened = (scope.open(form, as: .form), scope.open(verification, as: .verification))

        // Assert
        #expect(opened.0 != nil && opened.1 != nil)
        #expect(form.centred == 1 && verification.centred == 1)
        #expect(form.orderedAt == [Self.farOnBuiltin])
        #expect(verification.orderedAt == [Self.farOnBuiltin])
    }

    /// The main window is on the built-in display when `present()` first orders it front, with the placement of the
    /// window's parts, and it saves no frame from then on (its frame autosave name is cleared before the move).
    @Test func mainWindowIsPlacedBeforeItFirstShowsAndSavesNoPlacedFrame() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)
        window.setFrameAutosaveName("FabricMainWindowTest-\(UUID().uuidString)")

        // Act
        controller.present()

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(window.frameAutosaveName.isEmpty)
        #expect(window.saves.isEmpty)
    }

    /// Every later show of the main window goes through the on-screen half of its presentation
    /// (`SurfacePresentation.orderFront`), which places it first: the last state (an activation with no destination, an
    /// account whose store cannot be read) and `bringForward()`, which the Dock, Window › Fabric, the call window's name
    /// capsule and a Dock click with no window visible use. Each time the window was left on the external display, it
    /// is on the built-in display when AppKit's `showWindow(_:)` orders it front.
    @Test func mainWindowIsPlacedEachTimeItIsBroughtBack() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)

        // Act
        controller.showLastState()
        window.setFrame(Self.farOnExternal, display: false)
        controller.bringForward()

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin, Self.farOnBuiltin])
    }

    /// A Dock click with no window visible (`applicationShouldHandleReopen`) and the last state bring the main window
    /// back through the window's presentation, which places it before it shows on screen: off screen each records the
    /// main window shown (a plain `showWindow(_:)` would put it on screen unplaced, and record nothing).
    @Test func dockClickAndTheLastStateBringTheMainWindowBackThroughItsPresentation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let delegate = AppDelegate(composition: open.composition, events: AppEvents())
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            await open.close()
            return
        }
        let before = surfaces.events.filter { $0 == .shown(.mainWindow) }.count

        // Act
        let handled = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        open.window.showLastState()
        let after = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        await open.close()

        // Assert
        #expect(handled)
        #expect(after == before + 2)
    }
}

/// A window that records its frame each time it is asked to go on screen and never reaches the window server: every
/// way of ordering it front is overridden and none calls AppKit's. `center()` puts it at `centredFrame` (AppKit's own
/// reads the Mac's displays), and AppKit's frame saves are recorded instead of written to the defaults.
final class OrderRecordingWindow: NSWindow {
    /// The window's frame each time it was asked to go on screen, oldest first.
    private(set) var orderedAt: [CGRect] = []
    /// Where `center()` puts the window; it stays where it is when nil.
    var centredFrame: CGRect?
    /// How many times it was centred.
    private(set) var centred = 0
    /// The names a frame save was asked for (frame autosave), oldest first.
    private(set) var saves: [String] = []

    /// Moves the window to `centredFrame`.
    override func center() {
        centred += 1
        if let centredFrame {
            setFrame(centredFrame, display: false)
        }
    }

    /// Records the frame instead of ordering the window.
    override func makeKeyAndOrderFront(_ sender: Any?) {
        orderedAt.append(frame)
    }

    /// Records the frame instead of ordering the window.
    override func orderFront(_ sender: Any?) {
        orderedAt.append(frame)
    }

    /// Records the frame instead of ordering the window.
    override func orderFrontRegardless() {
        orderedAt.append(frame)
    }

    /// Records the frame instead of ordering the window in; ordering it out does nothing.
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWindow: Int) {
        if place != .out {
            orderedAt.append(frame)
        }
    }

    /// Records the save instead of writing it.
    override func saveFrame(usingName name: NSWindow.FrameAutosaveName) {
        saves.append(name)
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
