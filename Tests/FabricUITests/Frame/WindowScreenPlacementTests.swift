import AppKit
import FabricCore
import FabricUI
import Testing

/// `WindowScreenPlacement` and its watch over injected displays: the Studio Display as the primary screen and the Mac's
/// built-in display to its right. With `FABRIC_WINDOW_SCREEN=builtin` a window on the external display moves to the
/// built-in one with its size, inside its visible frame; nothing moves without the request, with one display, with no
/// built-in display, or for a window that already is there, lies on no display or follows a parent.
@MainActor
@Suite
struct WindowScreenPlacementTests {
    /// The external display, primary: 2560 x 1440 pt with a 25 pt menu bar.
    static let external = PlacementScreen(
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), isBuiltin: false)
    /// The built-in display to its right: 1512 x 982 pt with a 33 pt menu bar and a 60 pt Dock at its foot.
    static let builtin = PlacementScreen(
        frame: CGRect(x: 2560, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 2560, y: 60, width: 1512, height: 889), isBuiltin: true)
    /// A second external display, to the external one's left.
    static let otherExternal = PlacementScreen(
        frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055), isBuiltin: false)
    /// The environment of a queue job.
    static let asked = ["FABRIC_WINDOW_SCREEN": "builtin"]

    /// A placement for `environment` over `screens`.
    static func placement(_ environment: [String: String] = asked, _ screens: [PlacementScreen] = [external, builtin]) -> WindowScreenPlacement {
        WindowScreenPlacement(environment: environment, screens: { screens })
    }

    /// A borderless window at `frame`, never ordered on screen.
    static func window(_ frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// A window centred on the external display moves to the built-in one, keeps its size, lies inside its visible
    /// frame and stays centred there.
    @Test func windowOnTheExternalDisplayMovesToTheBuiltInOneWithItsSize() {
        // Arrange
        let window = Self.window(CGRect(x: 880, y: 400, width: 800, height: 615))
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(moved)
        #expect(window.frame.size == CGSize(width: 800, height: 615))
        #expect(Self.builtin.visibleFrame.contains(window.frame))
        #expect(window.frame == CGRect(x: 2916, y: 197, width: 800, height: 615))
    }

    /// A window in the external display's top left corner goes to the built-in display's top left corner.
    @Test func windowInACornerGoesToTheSameCorner() {
        // Arrange
        let window = Self.window(CGRect(x: 0, y: 815, width: 800, height: 600))
        let placement = Self.placement()

        // Act
        placement.place(window)

        // Assert
        #expect(window.frame == CGRect(x: 2560, y: 349, width: 800, height: 600))
    }

    /// A window larger than the built-in display's visible frame is shrunk to it and lies inside it.
    @Test func windowLargerThanTheBuiltInDisplayIsClampedInsideIt() {
        // Arrange
        let window = Self.window(CGRect(x: 100, y: 50, width: 2200, height: 1300))
        let placement = Self.placement()

        // Act
        placement.place(window)

        // Assert
        #expect(window.frame == Self.builtin.visibleFrame)
    }

    /// Without the request nothing moves, though both displays are there.
    @Test func nothingMovesWhenTheVariableIsUnset() {
        // Arrange
        let frame = CGRect(x: 880, y: 400, width: 800, height: 615)
        let window = Self.window(frame)
        let placement = Self.placement([:])

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
        #expect(placement.target == nil)
        #expect(placement.targetVisibleFrame == nil)
    }

    /// Another value of the variable is no request either.
    @Test func anotherValueOfTheVariableMovesNothing() {
        // Arrange
        let frame = CGRect(x: 880, y: 400, width: 800, height: 615)
        let window = Self.window(frame)
        let placement = Self.placement(["FABRIC_WINDOW_SCREEN": "main"])

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
    }

    /// With the built-in display the only one, nothing moves (there is no other display to keep windows off).
    @Test func nothingMovesWhenTheBuiltInDisplayIsTheOnlyOne() {
        // Arrange
        let frame = CGRect(x: 2600, y: 100, width: 800, height: 600)
        let window = Self.window(frame)
        let placement = Self.placement(Self.asked, [Self.builtin])

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
        #expect(placement.target == nil)
    }

    /// With two external displays and no built-in one, a window on the second display stays there.
    @Test func nothingMovesWhenNoDisplayIsBuiltIn() {
        // Arrange
        let frame = CGRect(x: -1500, y: 200, width: 800, height: 600)
        let window = Self.window(frame)
        let placement = Self.placement(Self.asked, [Self.external, Self.otherExternal])

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
        #expect(placement.target == nil)
    }

    /// A window already on the built-in display stays where it is.
    @Test func windowAlreadyOnTheBuiltInDisplayStays() {
        // Arrange
        let frame = CGRect(x: 2700, y: 100, width: 800, height: 600)
        let window = Self.window(frame)
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
    }

    /// A window built away from every display (shown on none) is not brought onto one.
    @Test func windowOnNoDisplayStays() {
        // Arrange
        let frame = CGRect(x: -20000, y: -20000, width: 800, height: 600)
        let window = Self.window(frame)
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
    }

    /// A menu-level window follows its parent and is not moved on its own.
    @Test func menuLevelWindowFollowsItsParent() {
        // Arrange
        let frame = CGRect(x: 880, y: 407, width: 200, height: 300)
        let window = Self.window(frame)
        window.level = .popUpMenu
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(!moved)
        #expect(window.frame == frame)
    }

    /// An alert or a modal panel (AppKit runs them at the modal panel level, centred on the main screen) is a window of
    /// its own and moves to the built-in display; only the levels above it follow a parent.
    @Test func modalPanelLevelWindowMovesToTheBuiltInDisplay() {
        // Arrange
        let window = Self.window(CGRect(x: 1040, y: 557, width: 480, height: 300))
        window.level = .modalPanel
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(moved)
        #expect(Self.builtin.visibleFrame.contains(window.frame))
    }

    /// A window lying mostly on the built-in display but reaching onto the external one (a restored frame that straddles
    /// the boundary) is pulled inside the built-in display's visible frame with its size, so none of it shows on the
    /// external display.
    @Test func windowStraddlingFromTheBuiltInDisplayIsPulledInsideIt() {
        // Arrange
        let window = Self.window(CGRect(x: 2300, y: 200, width: 800, height: 600))
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)

        // Assert
        #expect(moved)
        #expect(window.frame == CGRect(x: 2560, y: 200, width: 800, height: 600))
        #expect(Self.builtin.visibleFrame.contains(window.frame))
    }

    /// A straddling window taller than the built-in display's visible frame is shrunk to its height as it is pulled in.
    @Test func straddlingWindowTallerThanTheBuiltInDisplayIsShrunkInside() {
        // Arrange
        let window = Self.window(CGRect(x: 2400, y: 0, width: 1000, height: 1200))
        let placement = Self.placement()

        // Act
        placement.place(window)

        // Assert
        #expect(window.frame == CGRect(x: 2560, y: 60, width: 1000, height: 889))
    }

    /// The placement gives no frame for a window that lies on the built-in display alone, even partly under its menu
    /// bar: only another display's overlap moves it.
    @Test func windowOnTheBuiltInDisplayAloneGetsNoFrame() {
        // Arrange
        let placement = Self.placement()

        // Act
        let frame = placement.frame(for: CGRect(x: 2700, y: 400, width: 800, height: 570))

        // Assert
        #expect(frame == nil)
    }

    /// A window the placement moves stops saving its frame before the move: its frame autosave name is cleared, so
    /// AppKit saves neither the placed frame nor any later one over the frame the user left (`saveFrame(usingName:)`, which
    /// frame autosave calls on every change, is never called).
    @Test func windowThePlacementMovesSavesNoFrame() {
        // Arrange
        let window = SaveRecordingWindow(contentRect: CGRect(x: 880, y: 400, width: 800, height: 615), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let name = "FabricPlacementTest-\(UUID().uuidString)"
        window.setFrameAutosaveName(name)
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)
        window.setFrameOrigin(CGPoint(x: 2600, y: 100))

        // Assert
        #expect(moved)
        #expect(window.saves.isEmpty)
        #expect(window.frameAutosaveName.isEmpty)
    }

    /// A window the placement leaves where it is keeps its frame autosave name and saves its frame as always: the
    /// recorder sees AppKit's save of each change.
    @Test func windowThePlacementLeavesSavesItsFrameAsAlways() {
        // Arrange
        let window = SaveRecordingWindow(contentRect: CGRect(x: 2700, y: 100, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let name = "FabricPlacementTest-\(UUID().uuidString)"
        window.setFrameAutosaveName(name)
        let placement = Self.placement()

        // Act
        let moved = placement.place(window)
        window.setFrameOrigin(CGPoint(x: 2800, y: 120))

        // Assert
        #expect(!moved)
        #expect(window.frameAutosaveName == name)
        #expect(window.saves == [name])
    }

    /// `placeCentred(_:)` (the account's forms and the verification window, the quit dialog, the open and save panels)
    /// centres the window where AppKit centres it (here, as on the main display, the external one), then moves it to the
    /// built-in display, still centred.
    @Test func placeCentredCentresTheWindowThenPlacesIt() {
        // Arrange
        let window = CentringWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 615), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.centredFrame = CGRect(x: 880, y: 400, width: 800, height: 615)
        let placement = Self.placement()

        // Act
        placement.placeCentred(window)

        // Assert
        #expect(window.centred == 1)
        #expect(window.frame == CGRect(x: 2916, y: 197, width: 800, height: 615))
    }

    /// `showWindow(_:)` (the on-screen half of `SurfacePresentation.orderFront`, and the account scope's windows) moves a
    /// window controller's window on the external display to the built-in one before it shows it: the frame the window
    /// has as it is asked to show already lies there.
    @Test func showWindowPlacesTheWindowBeforeItShows() {
        // Arrange
        let controller = ShowRecordingController(window: Self.window(CGRect(x: 880, y: 400, width: 800, height: 615)))
        let placement = Self.placement()

        // Act
        placement.showWindow(controller)

        // Assert
        #expect(controller.shownAt == [CGRect(x: 2916, y: 197, width: 800, height: 615)])
    }

    /// The watch moves a window that became main on the external display, as it moves one that became key.
    @Test func watchPlacesAWindowThatBecameMain() {
        // Arrange
        let center = NotificationCenter()
        let watch = WindowScreenWatch(placement: Self.placement(), center: center)
        let window = Self.window(CGRect(x: 880, y: 400, width: 800, height: 615))
        watch.start()

        // Act
        center.post(name: NSWindow.didBecomeMainNotification, object: window)

        // Assert
        #expect(window.frame == CGRect(x: 2916, y: 197, width: 800, height: 615))
        #expect(watch.moves == 1)
    }

    /// The watch moves a window that became key on the external display, and leaves one whose occlusion changed
    /// without it becoming visible.
    @Test func watchPlacesAWindowThatBecameKeyButNotOneThatIsNotVisible() {
        // Arrange
        let center = NotificationCenter()
        let watch = WindowScreenWatch(placement: Self.placement(), center: center)
        let hidden = Self.window(CGRect(x: 100, y: 100, width: 400, height: 300))
        let keyed = Self.window(CGRect(x: 880, y: 400, width: 800, height: 615))
        watch.start()

        // Act
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: hidden)
        center.post(name: NSWindow.didBecomeKeyNotification, object: keyed)

        // Assert
        #expect(hidden.frame == CGRect(x: 100, y: 100, width: 400, height: 300))
        #expect(keyed.frame == CGRect(x: 2916, y: 197, width: 800, height: 615))
        #expect(watch.moves == 1)
    }

    /// A watch without the request moves nothing that becomes key.
    @Test func watchWithoutTheRequestMovesNothing() {
        // Arrange
        let center = NotificationCenter()
        let watch = WindowScreenWatch(placement: Self.placement([:]), center: center)
        let window = Self.window(CGRect(x: 880, y: 400, width: 800, height: 615))
        watch.start()

        // Act
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)

        // Assert
        #expect(window.frame == CGRect(x: 880, y: 400, width: 800, height: 615))
        #expect(watch.moves == 0)
    }

    /// A process started without the run's environment (a UI role macOS starts itself) that takes the stored request
    /// on gets a started watch, and it moves a window that became key on the external display to the built-in one.
    @Test func storedRequestTakenOnStartsAWatchThatPlacesWindows() throws {
        // Arrange
        let center = NotificationCenter()
        let environment = WindowScreenRequest.adopting("builtin\n", into: ["HOME": "/Users/someone"])
        let placement = WindowScreenPlacement(environment: environment, screens: { [Self.external, Self.builtin] })
        let window = Self.window(CGRect(x: 880, y: 400, width: 800, height: 615))

        // Act
        let watch = try #require(WindowScreenWatch.started(for: placement, center: center))
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)

        // Assert
        #expect(placement.target == Self.builtin)
        #expect(window.frame == CGRect(x: 2916, y: 197, width: 800, height: 615))
        #expect(watch.moves == 1)
    }

    /// A process with no request of its own and none stored gets no watch.
    @Test func noWatchStartsWithoutAStoredRequest() {
        // Arrange
        let environment = WindowScreenRequest.adopting(nil, into: ["HOME": "/Users/someone"])
        let placement = WindowScreenPlacement(environment: environment, screens: { [Self.external, Self.builtin] })

        // Act
        let watch = WindowScreenWatch.started(for: placement, center: NotificationCenter())

        // Assert
        #expect(watch == nil)
    }
}

/// A window controller that records its window's frame each time it is asked to show it, and never shows it.
final class ShowRecordingController: NSWindowController {
    /// The window's frame at each show, oldest first.
    private(set) var shownAt: [CGRect] = []

    /// Records the frame instead of showing the window.
    override func showWindow(_ sender: Any?) {
        shownAt.append(window?.frame ?? .null)
    }
}

/// A window whose frame saves are recorded instead of written to the defaults: frame autosave calls
/// `saveFrame(usingName:)` on every change of a window with an autosave name.
final class SaveRecordingWindow: NSWindow {
    /// The names a save was asked for, oldest first.
    private(set) var saves: [String] = []

    /// Records the save instead of writing it.
    override func saveFrame(usingName name: NSWindow.FrameAutosaveName) {
        saves.append(name)
    }
}

/// A window that centres where a test says AppKit would centre it (AppKit's own `center()` reads the Mac's displays), and
/// counts its centrings.
final class CentringWindow: NSWindow {
    /// Where `center()` puts the window; it stays where it is when nil.
    var centredFrame: CGRect?
    /// How many times it was centred.
    private(set) var centred = 0

    /// Moves the window to `centredFrame`.
    override func center() {
        centred += 1
        if let centredFrame {
            setFrame(centredFrame, display: false)
        }
    }
}
