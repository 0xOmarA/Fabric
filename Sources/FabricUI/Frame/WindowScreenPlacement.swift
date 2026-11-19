package import AppKit
internal import FabricCore
internal import FabricPresentation

/// One display as `WindowScreenPlacement` reads it: its frame and visible frame in AppKit's global coordinates, and
/// whether it is the Mac's own built-in display.
nonisolated package struct PlacementScreen: Sendable, Equatable {
    /// The whole display.
    package let frame: CGRect
    /// The part of it outside the menu bar and the Dock.
    package let visibleFrame: CGRect
    /// Whether `CGDisplayIsBuiltin` holds for its display.
    package let isBuiltin: Bool

    /// A display from its parts.
    package init(frame: CGRect, visibleFrame: CGRect, isBuiltin: Bool) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isBuiltin = isBuiltin
    }
}

extension PlacementScreen {
    /// The attached displays (`NSScreen.screens`, primary first), each marked built-in when `CGDisplayIsBuiltin` holds
    /// for its display id.
    package static func attached() -> [PlacementScreen] {
        NSScreen.screens.map { screen in
            PlacementScreen(frame: screen.frame, visibleFrame: screen.visibleFrame, isBuiltin: isBuiltin(screen))
        }
    }

    /// Whether `screen` is the Mac's built-in display: `CGDisplayIsBuiltin` holds for its display id.
    package static func isBuiltin(_ screen: NSScreen) -> Bool {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
    }
}

/// Which display the windows of a run open on: with `FABRIC_WINDOW_SCREEN=builtin` (`WindowScreenRequest`; the machine
/// queue sets it for every job, so runs and tests keep their windows off the external display someone works on) and a
/// built-in display connected beside another one, every top-level window is moved onto the built-in display, keeping
/// its size and its place within the visible frame (a centred window stays centred, one in a corner stays in that
/// corner), shrunk only when it would not fit. A window that lies mostly on the built-in display but reaches onto
/// another one is pulled inside the built-in display's visible frame. A window on no display at all (built away from
/// every screen) stays where it is: it shows on none. Sheets, child windows, popovers, menus and panels above the modal
/// level follow their parent and are never moved. With the variable unset, with one display, or with no built-in
/// display, nothing moves.
///
/// The variable is read in every process. It changes where windows appear, never what any of them shows, and never a
/// position the user chose: a window it moves stops saving its frame for the rest of the process (its frame autosave
/// name is cleared before the move, which keeps the frame saved under it; the call window, which saves its own frames,
/// is told through `PlacedFrameKeeping`), so the frame saved before comes back in the next run without the request. A
/// window it did not have to move (already on the built-in display, or no request) saves its frame as always. A call
/// window with no frame saved for its layout opens on a display the run chose (the main window's, which the placement
/// moved, or the built-in one) and, while there is a target, saves none either (`CallWindowController`).
///
/// Every show path places its window before ordering it front, never after: a window or window controller through
/// `place(_:)`, `placeCentred(_:)` or `showWindow(_:)`, an app-modal session through `runModal(for:)`, a window already
/// on screen that takes a new frame through `place(_:at:)`, which gives it its placed frame in one step. An open or save
/// panel is never run as a panel of its own, which AppKit centres on the main display as it shows it: it runs as a
/// sheet on the placed window that asked for it (`FilePanels`). While there is a target, a sheet begun on a window that
/// is ordered out (closed, or never shown) would run as a window of its own on the main display, so the window is placed
/// and brought forward first: the main window's Export Logs and Report a Problem sheets, and the window's prompts and
/// the account's details sheet through the app role's `PromptWindows` (which leaves a miniaturised window and a window
/// that was on screen when the app hid alone, since a sheet waits with those, and only places a window closed before
/// the app hid). docs/TESTING.md section 2 "UI" lists the sheets that begin without that step. The watch is no
/// substitute: a window ordered front while Fabric is not active goes behind the active app's key window and becomes
/// neither key nor main, so the watch would move it only once it is visible on the other display.
///
/// ```swift
/// WindowScreenPlacement.process.place(window)          // before ordering it front: no flash on the other display
/// window.makeKeyAndOrderFront(nil)
/// WindowScreenPlacement.process.showWindow(settings)   // a window controller's window, placed, then shown
/// WindowScreenPlacement.process.place(panel, at: saved) // a window on screen goes straight to its placed frame
/// ```
package struct WindowScreenPlacement {
    /// Whether the environment asked for the built-in display.
    package let isRequested: Bool
    /// The attached displays, read at every placement.
    private let screens: @MainActor () -> [PlacementScreen]

    /// A placement for `environment` over the displays `screens` lists.
    package init(environment: [String: String], screens: @escaping @MainActor () -> [PlacementScreen]) {
        isRequested = WindowScreenRequest.asksForBuiltin(environment)
        self.screens = screens
    }

    /// The placement of this process: its environment over the attached displays.
    package static let process = WindowScreenPlacement(environment: ProcessInfo.processInfo.environment, screens: PlacementScreen.attached)

    /// The display windows go to: the built-in one, when the environment asks for it and another display is attached.
    package var target: PlacementScreen? {
        guard isRequested else {
            return nil
        }
        let all = screens()
        guard all.count > 1 else {
            return nil
        }
        return all.first(where: \.isBuiltin)
    }

    /// The frame a window whose frame is `frame` moves to, or nil when it stays: no target, it lies on no display, or
    /// it lies on the target display alone. A window lying mostly on another display is carried over (`moved`); one
    /// lying mostly on the target that reaches onto another display is pulled inside the target's visible frame
    /// (`pulledInside`), so no part of it shows on the other display.
    package func frame(for frame: CGRect) -> CGRect? {
        guard let target else {
            return nil
        }
        let overlaps = screens().map { ($0, Self.area(of: $0.frame.intersection(frame))) }.filter { $0.1 > 0 }
        guard let source = overlaps.max(by: { $0.1 < $1.1 })?.0 else {
            return nil
        }
        guard source == target else {
            return Self.moved(frame, from: source.visibleFrame, into: target.visibleFrame)
        }
        guard overlaps.contains(where: { $0.0 != target }) else {
            return nil
        }
        let pulled = Self.pulledInside(frame, target.visibleFrame)
        return pulled == frame ? nil : pulled
    }

    /// Moves `window` onto the target display when it is a top-level window elsewhere (see `followsParent(_:)`); true
    /// when it moved. A window in full screen stays where it is. A window it moves stops saving its frame
    /// (`keepSavedFrame(of:)`), before the move, so the move itself is never saved either.
    @discardableResult
    package func place(_ window: NSWindow) -> Bool {
        guard !Self.followsParent(window), !window.styleMask.contains(.fullScreen), let moved = frame(for: window.frame) else {
            return false
        }
        Self.keepSavedFrame(of: window)
        window.setFrame(moved, display: window.isVisible)
        return true
    }

    /// Gives `window` the frame `frame` in one step, or the frame it moves to on the target display when `frame` lies
    /// elsewhere (`frame(for:)`): a window on screen goes straight to where it ends and never shows at `frame` first.
    /// A window that follows its parent or is in full screen takes `frame` as it is. A window it moves stops saving its
    /// frame (`keepSavedFrame(of:)`) before it takes the frame; true when it moved.
    @discardableResult
    package func place(_ window: NSWindow, at frame: CGRect) -> Bool {
        let moved = Self.followsParent(window) || window.styleMask.contains(.fullScreen) ? nil : self.frame(for: frame)
        if moved != nil {
            Self.keepSavedFrame(of: window)
        }
        window.setFrame(moved ?? frame, display: window.isVisible)
        return moved != nil
    }

    /// Centres `window` (`NSWindow.center()`), then places it (`place(_:)`): with a target it ends centred on the
    /// target display, with none it is centred where AppKit centres it (a form, the verification window, a dialog).
    package func placeCentred(_ window: NSWindow) {
        window.center()
        place(window)
    }

    /// Places `controller`'s window (`place(_:)`), then shows it (`NSWindowController.showWindow(_:)`), opening it when
    /// it is closed.
    package func showWindow(_ controller: NSWindowController) {
        if let window = controller.window {
            place(window)
        }
        controller.showWindow(nil)
    }

    /// Runs an app-modal session on `window` (`NSApplication.runModal(for:)`) once it is centred on the target display
    /// (`placeCentred(_:)`) and shown there: the session starts on a window that is already visible, so AppKit shows it
    /// nowhere else first. Returns how the session ended.
    @discardableResult
    package func runModal(for window: NSWindow) -> NSApplication.ModalResponse {
        placeCentred(window)
        window.makeKeyAndOrderFront(nil)
        return NSApp.runModal(for: window)
    }

    /// The visible frame windows of their own open in (a ring panel's corner, a call window's first frame): the
    /// target's, nil when there is none.
    package var targetVisibleFrame: CGRect? {
        target?.visibleFrame
    }

    /// Whether `window` goes wherever its parent goes and is never moved on its own: a sheet, a child window, a
    /// popover, or a menu, tooltip or status item (any level above the modal panels').
    package static func followsParent(_ window: NSWindow) -> Bool {
        window.isSheet || window.sheetParent != nil || window.parent != nil || window.level.rawValue > NSWindow.Level.modalPanel.rawValue
            || NSStringFromClass(type(of: window)).contains("Popover")
    }

    /// Stops `window` saving its frame from now on, so neither the frame the placement gives it nor any later one of
    /// this process replaces the frame saved before: its frame autosave name is cleared (the saved frame stays in the
    /// defaults), and a window that saves its frame itself hears that it was placed (`PlacedFrameKeeping`).
    private static func keepSavedFrame(of window: NSWindow) {
        if !window.frameAutosaveName.isEmpty {
            window.setFrameAutosaveName("")
        }
        if let keeping = window as? any PlacedFrameKeeping {
            keeping.wasPlaced = true
        }
    }

    /// `frame` moved from the visible frame `source` into `target`: the same size (shrunk to fit), at the same
    /// fraction of the free room on each axis, rounded and clamped inside `target`.
    package static func moved(_ frame: CGRect, from source: CGRect, into target: CGRect) -> CGRect {
        let width = min(frame.width, target.width)
        let height = min(frame.height, target.height)
        let x = axis(frame.minX, frame.width, in: source.minX, source.width, to: target.minX, target.width, size: width)
        let y = axis(frame.minY, frame.height, in: source.minY, source.height, to: target.minY, target.height, size: height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// `frame` pulled inside `target` by the least movement: the same size (shrunk to fit), each edge that lies outside
    /// brought to `target`'s edge.
    package static func pulledInside(_ frame: CGRect, _ target: CGRect) -> CGRect {
        let width = min(frame.width, target.width)
        let height = min(frame.height, target.height)
        let x = min(max(frame.minX, target.minX), target.maxX - width)
        let y = min(max(frame.minY, target.minY), target.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// One coordinate of `moved`: the origin `origin` of a span of `length` within `sourceMin...+sourceLength`, carried
    /// to the same fraction of the room a span of `size` has within `targetMin...+targetLength`.
    private static func axis(
        _ origin: CGFloat, _ length: CGFloat, in sourceMin: CGFloat, _ sourceLength: CGFloat, to targetMin: CGFloat, _ targetLength: CGFloat,
        size: CGFloat
    ) -> CGFloat {
        let room = sourceLength - length
        let fraction = room > 0 ? min(max((origin - sourceMin) / room, 0), 1) : 0.5
        let placed = (targetMin + fraction * (targetLength - size)).rounded()
        return min(max(placed, targetMin), targetMin + targetLength - size)
    }

    /// The area of `rect`, zero when it is null or empty.
    private static func area(of rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}

/// A window that saves its frame itself rather than through frame autosave (the call window, whose controller keeps
/// one frame per layout, `CallWindowPlacement`): `WindowScreenPlacement` marks it when it moves it, and from then on it
/// saves no frame, so the placement's frame never replaces the one the user left.
protocol PlacedFrameKeeping: NSWindow {
    /// Whether `WindowScreenPlacement` moved the window: from then on it saves no frame.
    var wasPlaced: Bool { get set }
}

/// The hook that keeps a process's windows on `WindowScreenPlacement`'s target: every window that becomes visible
/// (its occlusion state gains `.visible`) or becomes key or main on another display is placed, including the windows
/// of modal sessions (`NSAlert.runModal`, `NSApp.runModal(for:)`), which AppKit centres on the main screen as they
/// show. Its observers run inside each post (AppKit posts these on the main thread), so they also run inside a modal
/// session's run loop. It is a backstop for what AppKit shows itself, never a show path: whatever it moves was visible
/// on the other display first.
///
/// ```swift
/// WindowScreenWatch.installForProcess()   // at launch, before the first window shows
/// ```
package final class WindowScreenWatch {
    /// The placement it applies.
    private let placement: WindowScreenPlacement
    /// Where it observes.
    private let center: NotificationCenter
    /// Its observations, one per trigger.
    private var observations: [NotificationObservation] = []
    /// How many windows it moved.
    package private(set) var moves = 0

    /// The notifications it places a window on.
    package static let triggers: [Notification.Name] = [
        NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
    ]

    /// A watch applying `placement` to the windows `center` reports; it observes from `start()`.
    package init(placement: WindowScreenPlacement, center: NotificationCenter = .default) {
        self.placement = placement
        self.center = center
    }

    /// Observes every window's triggers, inside each post (`NotificationObservation`, so also inside a modal session).
    package func start() {
        guard observations.isEmpty else {
            return
        }
        observations = Self.triggers.map { name in
            NotificationObservation(center: center, duringPostOf: [name]) { [weak self] object in
                if let window = object as? NSWindow {
                    self?.handle(name, of: window)
                }
            }
        }
    }

    /// Places `window` after `name`; an occlusion change only when the window became visible.
    package func handle(_ name: Notification.Name, of window: NSWindow) {
        if name == NSWindow.didChangeOcclusionStateNotification, !window.occlusionState.contains(.visible) {
            return
        }
        if placement.place(window) {
            moves += 1
        }
    }

    /// The watch of this process, absent until installed.
    private static var installed: WindowScreenWatch?

    /// Whether the process installed a placement watch.
    package static var isInstalled: Bool { installed != nil }

    /// Installs the process's watch once, applying `placement`, when it asks for the built-in display; nothing
    /// otherwise. A process launchd or LaunchServices may start without the run's environment passes a placement over
    /// the environment it takes the request on into (the platform probe's UI roles, `ProbeWindowScreen`).
    package static func installForProcess(placement: WindowScreenPlacement = .process) {
        guard installed == nil, let watch = started(for: placement) else {
            return
        }
        installed = watch
    }

    /// A watch observing `center` for `placement`, started, or nil when `placement` does not ask for the built-in
    /// display (`installForProcess(placement:)` keeps the one it gets).
    package static func started(for placement: WindowScreenPlacement, center: NotificationCenter = .default) -> WindowScreenWatch? {
        guard placement.isRequested else {
            return nil
        }
        let watch = WindowScreenWatch(placement: placement, center: center)
        watch.start()
        return watch
    }
}
