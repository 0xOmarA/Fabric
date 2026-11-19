package import AppKit
package import FabricCore
internal import FabricPresentation

/// Records the geometry AppKit reports for the main window, without handling its drag events.
package final class WindowMovementLog {
    /// The four frame setters a caller can reach on the shell.
    enum FrameSetter: String {
        /// The immediate frame setter.
        case setFrame
        /// The frame setter with an animation flag.
        case setFrameAnimate
        /// The bottom-left origin setter.
        case setFrameOrigin
        /// The top-left origin setter.
        case setFrameTopLeftPoint
    }

    /// The screen or backing-properties notification that supplied a boundary sample.
    private enum Boundary: String {
        /// The window's screen changed.
        case screen
        /// The window's backing properties changed.
        case backing
    }

    /// The first, periodic or final observation of a move.
    private enum MoveSample: String {
        /// AppKit is about to move the window.
        case begin
        /// AppKit moved the window.
        case move
        /// The button was released.
        case end
    }

    /// Only the app role enables the process's default observer.
    private static var processClock: OpenedClock?
    /// The window being observed.
    private weak var window: NSWindow?
    /// Observers restricted to the shell that owns this log.
    private var observations: [NotificationObservation] = []
    /// Observes the main event loop, including AppKit's drag tracking mode.
    private var loopObserver: CFRunLoopObserver?
    /// Most recent frame seen before the current notification.
    private var lastFrame = CGRect.zero
    /// Display from the last screen notification or start of the move.
    private var lastScreen = ScreenGeometry(nil)
    /// Window scale from the last backing notification or start of the move.
    private var lastScale: CGFloat = 0
    /// True between will-move and the run loop observing mouse release.
    private var moving = false
    /// Monotonic time of the last ordinary move sample, absent until the first did-move.
    private var lastSampleTime: Duration?
    /// Monotonic time at which the loop last finished processing work before waiting.
    private var lastTurn: Duration?
    /// Monotonic time at which the loop last woke up.
    private var lastWake: Duration?
    /// Reads the pointer in screen coordinates.
    private let pointer: () -> CGPoint
    /// Reads the elapsed time on a monotonic clock.
    private let now: () -> Duration
    /// Reads whether the primary button is currently down.
    private let leftButtonDown: () -> Bool

    /// Enables the main window's diagnostics and records the placement configuration at launch.
    package static func startForProcess(environmentSet: Bool, screenWatch: Bool, time: TimeSource) {
        processClock = OpenedClock.continuous(of: time)
        Log.windowMove.notice("launch environmentSet=\(environmentSet ? 1 : 0) screenWatch=\(screenWatch ? 1 : 0)")
    }

    /// A diagnostic observer for an app window. Offscreen window tests can supply their own input sources.
    package static func forWindow() -> WindowMovementLog? {
        guard let processClock else {
            return nil
        }
        return WindowMovementLog(
            pointer: { NSEvent.mouseLocation }, now: { processClock.elapsed() },
            leftButtonDown: { NSEvent.pressedMouseButtons & 1 != 0 })
    }

    /// An observer with sources for position, time and mouse release.
    package init(pointer: @escaping () -> CGPoint, now: @escaping () -> Duration, leftButtonDown: @escaping () -> Bool) {
        self.pointer = pointer
        self.now = now
        self.leftButtonDown = leftButtonDown
    }

    /// In screen points, positive to the right and down from the window's top-left.
    package static func offset(pointer: CGPoint, from frame: CGRect) -> CGPoint {
        CGPoint(x: pointer.x - frame.minX, y: frame.maxY - pointer.y)
    }

    /// Subscribes to the shell's notifications before it is placed or shown.
    func observe(_ window: NSWindow) {
        self.window = window
        lastFrame = window.frame
        lastScreen = ScreenGeometry(window.screen)
        lastScale = window.backingScaleFactor
        observations = [
            observe(NSWindow.willMoveNotification, on: window) { $0.beginMove() },
            observe(NSWindow.didMoveNotification, on: window) { $0.didMove() },
            observe(NSWindow.didChangeScreenNotification, on: window) { $0.changed(.screen) },
            observe(NSWindow.didChangeBackingPropertiesNotification, on: window) { $0.changed(.backing) },
        ]
        let activities: CFRunLoopActivity = [.beforeWaiting, .afterWaiting]
        if let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0, { [weak self] _, activity in
            MainActor.assumeIsolated {
                self?.runLoop(activity)
            }
        }) {
            loopObserver = observer
            let main = CFRunLoopGetMain()
            CFRunLoopAddObserver(main, observer, .commonModes)
            CFRunLoopAddObserver(main, observer, CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
        }
    }

    /// Removes the run-loop observer when the shell releases this log.
    isolated deinit {
        if let loopObserver {
            CFRunLoopObserverInvalidate(loopObserver)
        }
    }

    /// Records the original frame and the request before AppKit can change either the frame or the move state.
    func frameRequest(_ setter: FrameSetter, from old: CGRect, to requested: CGRect) {
        guard let window else {
            return
        }
        lastFrame = old
        Log.windowMove.notice(
            "\(setter.rawValue, privacy: .public) window=\(window.windowNumber) moving=\(self.moving ? 1 : 0) old=\(Self.numbers(old), privacy: .public) requested=\(Self.numbers(requested), privacy: .public)")
    }

    /// Checks for release after event processing. AppKit can consume mouse-up inside its native tracking loop.
    package func finishIfReleased() {
        guard moving, !leftButtonDown(), let window else {
            return
        }
        moving = false
        lastFrame = window.frame
        sample(.end, window: window, frame: lastFrame)
    }

    /// Registers one synchronous, window-specific observation.
    private func observe(_ name: Notification.Name, on window: NSWindow, handle: @escaping (WindowMovementLog) -> Void) -> NotificationObservation {
        NotificationObservation(center: .default, names: [name], object: window, delivery: .duringPost) { [weak self] in
            if let self {
                handle(self)
            }
        }
    }

    /// Captures the grab point before AppKit moves the window.
    private func beginMove() {
        guard !moving, let window else {
            return
        }
        moving = true
        lastSampleTime = nil
        lastFrame = window.frame
        lastScreen = ScreenGeometry(window.screen)
        lastScale = window.backingScaleFactor
        sample(.begin, window: window, frame: lastFrame)
    }

    /// Keeps the preceding frame for a boundary and reads the pointer only when a move sample is due.
    private func didMove() {
        guard let window else {
            return
        }
        lastFrame = window.frame
        guard moving else {
            return
        }
        let time = now()
        if let lastSampleTime, time - lastSampleTime < .milliseconds(100) {
            return
        }
        lastSampleTime = time
        sample(.move, window: window, frame: lastFrame)
    }

    /// Captures boundary geometry immediately, regardless of the move sample rate.
    private func changed(_ boundary: Boundary) {
        guard let window else {
            return
        }
        let time = now()
        let frame = window.frame
        let screen = ScreenGeometry(window.screen)
        let scale = window.backingScaleFactor
        let mouse = pointer()
        let offset = Self.offset(pointer: mouse, from: frame)
        Log.windowMove.notice(
            "\(boundary.rawValue, privacy: .public) window=\(window.windowNumber) old=\(Self.numbers(self.lastFrame), privacy: .public) new=\(Self.numbers(frame), privacy: .public) oldScreen=\(self.lastScreen.numbers, privacy: .public) newScreen=\(screen.numbers, privacy: .public) scale=\(Double(self.lastScale)),\(Double(scale)) mouse=\(Self.numbers(mouse), privacy: .public) offset=\(Self.numbers(offset), privacy: .public)")
        lastFrame = frame
        switch boundary {
        case .screen:
            lastScreen = screen
            let turn = lastTurn.map { Self.milliseconds(time - $0) } ?? -1
            let awake = lastWake.map { Self.milliseconds(time - max($0, lastTurn ?? $0)) } ?? -1
            Log.windowMove.notice("screenTiming window=\(window.windowNumber) turnMs=\(turn) awakeMs=\(awake)")
        case .backing:
            lastScale = scale
        }
    }

    /// Writes one move sample in global screen points.
    private func sample(_ kind: MoveSample, window: NSWindow, frame: CGRect) {
        let offset = Self.offset(pointer: pointer(), from: frame)
        Log.windowMove.notice(
            "\(kind.rawValue, privacy: .public) window=\(window.windowNumber) frame=\(Self.numbers(frame), privacy: .public) offset=\(Self.numbers(offset), privacy: .public)")
    }

    /// Marks a turn or detects release when AppKit is about to wait for events again.
    private func runLoop(_ activity: CFRunLoopActivity) {
        switch activity {
        case .beforeWaiting:
            lastTurn = now()
            finishIfReleased()
        case .afterWaiting:
            lastWake = now()
        default:
            break
        }
    }

    /// Whole milliseconds for the loop timing line.
    private static func milliseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
    }

    /// An x,y pair in screen points.
    private static func numbers(_ point: CGPoint) -> String {
        "\(Double(point.x)),\(Double(point.y))"
    }

    /// An x,y,width,height tuple in screen points.
    private static func numbers(_ frame: CGRect) -> String {
        "\(numbers(frame.origin)),\(Double(frame.width)),\(Double(frame.height))"
    }

    /// A display frame and scale, captured as numbers so later changes to the display cannot rewrite history.
    private struct ScreenGeometry {
        /// The frame in screen points.
        let frame: CGRect
        /// Backing pixels per screen point, or zero when the window has no screen.
        let scale: CGFloat

        /// Captures a screen, or zeros when there is none.
        init(_ screen: NSScreen?) {
            frame = screen?.frame ?? .zero
            scale = screen?.backingScaleFactor ?? 0
        }

        /// An x,y,width,height,scale tuple.
        var numbers: String { "\(WindowMovementLog.numbers(frame)),\(Double(scale))" }
    }
}
