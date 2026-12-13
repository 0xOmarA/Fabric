package import AppKit
internal import FabricCore
internal import FabricPresentation
package import FabricRuntime

/// One container's hover (a list, the transcript, a page of buttons), decided as a pure function of where the pointer
/// really is and what is laid out there, never from the order of AppKit's enter and exit events.
///
/// The container gets one tracking area over its visible bounds, with moves and enter and exit. On each of its events,
/// and whenever anything could have changed under a pointer that did not move (the container calls `recompute` on a
/// scroll, a layout or a reload; the tracker itself follows the window becoming or stopping being key, a sheet
/// attaching to it, and the app becoming active or inactive), the tracker reads the pointer from the window
/// (`mouseLocationOutsideOfEventStream`, or a test's `pointerSource`) and asks the container which one element is
/// under it, or none. A change updates the look and cursor. A container can also observe physical pointer movement
/// to distinguish it from scrolling beneath a stationary pointer.
/// An exit, a pointer outside the container's visible bounds, a window with a sheet attached or under another window at
/// the pointer, all answer none. The one thing taken from AppKit is what every Mac app relies on: a tracking area with
/// moves delivers moves while the pointer is inside it and one exit when it leaves.
///
/// Each change of the answer is traced in the `hover` log category (`HoverTrace`): the container's kind, the element's
/// kind, what the window's hit test returned (a class name) and whether the window is key, never anything of the
/// content, at most a few lines a second.
///
/// Putting a container on the tracker (the room list, `RoomListViewController`, is the worked example):
/// 1. Hold one `HoverTracker<Element>(container: kind, clock: environment.clock)`, `Element` the container's row
///    identity (stable across reloads, never an index), adding a case to `HoverContainerKind` (and `HoverElementKind`).
/// 2. As the view is built, set `element` (the one element the layout puts under a window point; nil where
///    `windowHit(at:)` lands outside the container's scroll view, so a scrim, card or capsule over it takes the hover),
///    `elementKind`, and `changed` (show the look, and the pointing hand where a click acts, on the element's loaded
///    view and drop it on every other); give each view the look for `current` as it is configured or reused.
/// 3. Call `install(on:)` with the container view (its scroll view) from `viewDidLayout` or `updateTrackingAreas`;
///    call `recompute(.scroll)` when the clip view's bounds change and `recompute(.layout)` after every reload, update
///    or relayout; remove every per-row or per-control tracking area the container's views had.
/// 4. Test with no model of AppKit: set `tracker.pointerSource = { point }` and call `recompute(.move)` as the pointer
///    moves (and `.exit` as it leaves); after moves, scrolls and reloads, assert that at most one element shows the look
///    and that it is the one under the pointer, none under an overlay (`SidebarHoverTests` shows each).
/// 5. Each change is traced in the `hover` log category on its own; nothing more to add.
@MainActor
package final class HoverTracker<Element: Hashable> {
    /// The element hovered now, or nil.
    package private(set) var current: Element?
    /// Where the pointer is, in window coordinates, in place of the window's pointer: tests set it, as no test moves the
    /// real pointer. Nil reads the window.
    package var pointerSource: (() -> CGPoint?)?

    /// Reports changes in the pointer's window coordinates, including moves within the same element.
    package var pointerMoved: ((Element?) -> Void)?

    /// The last sampled pointer position, independent of changes to the layout underneath.
    private var lastPoint: CGPoint?
    /// Where keyboard navigation took over. Layout under a resting pointer is not a new choice.
    private var parkedPointer: CGPoint?

    /// The container.
    private weak var view: NSView?
    /// The element under a point (window coordinates, inside the container's visible bounds); the container sets it.
    package var element: (CGPoint) -> Element? = { _ in nil }
    /// The kind of an element, for the trace; the container sets it.
    package var elementKind: (Element?) -> HoverElementKind = { _ in .none }
    /// Hears the answer change, with the old answer and the new; the container sets it.
    package var changed: (Element?, Element?) -> Void = { _, _ in }
    /// The trace of the answer's changes.
    private let trace: HoverTrace
    /// The tracking area's owner.
    private let area = HoverArea()
    /// The tracking area installed.
    private var installed: NSTrackingArea?
    /// The window and app notifications followed.
    private var observations: [NotificationObservation] = []
    /// The window those observations follow.
    private weak var observedWindow: NSWindow?

    /// A tracker of a container of `kind`, whose trace counts its lines a second on `clock`; the container sets
    /// `element`, `elementKind` and `changed` as it is built.
    package init(container kind: HoverContainerKind, clock: any InstantClock) {
        trace = HoverTrace(container: kind, clock: clock)
        area.onEvent = { [weak self] event in
            self?.recompute(event == .exited ? .exit : .move)
        }
    }

    /// Installs the tracking area on `view`, the container, in place of the one installed before; call it from the
    /// view's `updateTrackingAreas` (and once when the view joins its window).
    package func install(on view: NSView) {
        if let installed, let previous = self.view {
            previous.removeTrackingArea(installed)
        }
        self.view = view
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: area)
        view.addTrackingArea(tracking)
        installed = tracking
        observe(FormKit.window(of: view))
    }

    /// Decides the hover again for where the pointer is now, after `cause`; the container shows a change.
    package func recompute(_ cause: HoverCause = .layout) {
        let point = cause == .exit ? nil : pointerLocation()
        if cause == .exit || (cause == .move && point != parkedPointer) { parkedPointer = nil }
        let next = parkedPointer == nil ? point.flatMap { point in inside(point) ? element(point) : nil } : nil
        let didMove = pointerMoved != nil && cause == .move && point != nil && point != lastPoint
        if pointerMoved != nil, let point { lastPoint = point }
        defer {
            if didMove { pointerMoved?(next) }
        }
        guard next != current else {
            return
        }
        let old = current
        current = next
        changed(old, next)
        trace.changed(to: elementKind(next), cause: cause, hit: point.flatMap(hitClass(at:)), key: view.flatMap { FormKit.window(of: $0) }?.isKeyWindow == true)
    }

    /// Hide the pointer affordances during keyboard navigation. Moving even within the original
    /// row should bring them back, but an automatic scroll or a stationary mouse-enter should not.
    func pauseUntilPointerMoves() {
        guard let point = pointerLocation(), inside(point) else { return }
        parkedPointer = point
        recompute(.key)
    }

    /// Forgets the answer without telling the container, for a container that drops every look itself (a reload).
    package func forget() {
        current = nil
        lastPoint = nil
        parkedPointer = nil
    }

    /// Where the pointer is, in window coordinates: the test's source, else the window's own pointer while the window
    /// shows, has no sheet attached and is the window under the pointer.
    private func pointerLocation() -> CGPoint? {
        if let pointerSource {
            return pointerSource()
        }
        guard let view, let window = FormKit.window(of: view), window.isVisible, window.attachedSheet == nil,
            NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        else {
            return nil
        }
        return window.mouseLocationOutsideOfEventStream
    }

    /// Whether `point` (window coordinates) is in the shown part of the container.
    private func inside(_ point: CGPoint) -> Bool {
        guard let view else {
            return false
        }
        return view.visibleRect.contains(view.convert(point, from: nil))
    }

    /// The class of the view the window hits at `point`, for the trace.
    private func hitClass(at point: CGPoint) -> String? {
        guard let view, case .view(let hit) = view.windowHit(at: point) else {
            return nil
        }
        return NSStringFromClass(type(of: hit))
    }

    /// Follows `window`'s key state and sheets and the app's activity, which change what the answer may be.
    private func observe(_ window: NSWindow?) {
        guard window !== observedWindow || observations.isEmpty else {
            return
        }
        observedWindow = window
        let windowNames: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification,
        ]
        observations =
            (window.map { [NotificationObservation(center: .default, names: windowNames, object: $0, delivery: .duringPost) { [weak self] in self?.recompute(.key) }] } ?? [])
            + [
                NotificationObservation(
                    center: .default, names: [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification], object: nil, delivery: .duringPost
                ) { [weak self] in self?.recompute(.key) }
            ]
    }
}

/// A view that shows a hover look its container's tracker decides.
@MainActor
package protocol HoverLook: NSView {
    /// Shows or drops the hover look.
    func showHover(_ on: Bool)
}

/// What made the tracker decide again.
nonisolated package enum HoverCause: Sendable, Equatable {
    /// The pointer moved in the container.
    case move
    /// The pointer left the container.
    case exit
    /// The container scrolled under the pointer.
    case scroll
    /// The container laid out or reloaded its elements.
    case layout
    /// The window's key state or sheet, or the app's activity, changed.
    case key
}

/// The containers that keep a hover, named in the trace.
nonisolated package enum HoverContainerKind: Sendable, Equatable {
    /// The sidebar's room list.
    case sidebar
    /// A conversation's or thread's transcript.
    case timeline
    /// The Files tab's grid of tiles and document rows.
    case filesGrid
    /// A card of the details sheet or the profile panel: its pressable rows.
    case detailsCard
    /// Browse Public Rooms' list of rooms.
    case directory
    /// The space browser's groups of rooms.
    case spaceBrowser
    /// Search's results list.
    case searchResults
    /// Search's suggestions panel.
    case searchSuggestions
    /// The sticker picker's scrolling grid.
    case stickerPicker
    /// The Drafts & sent page's drafts or sent messages.
    case draftsAndSent
}

/// The kinds of element a hover may be on, named in the trace (never what the element shows).
nonisolated package enum HoverElementKind: Sendable, Equatable {
    /// None.
    case none
    /// A list row.
    case row
    /// A section header of a list.
    case header
    /// A message row.
    case message
    /// A message, through its hover bar.
    case bar
    /// A cell of a message's hover bar.
    case barCell
    /// A message's replies bar.
    case repliesBar
    /// A link or a pill in a message.
    case link
    /// A link preview card.
    case previewCard
    /// A tile or a document row of the Files tab.
    case fileItem
}

/// The owner of a tracker's tracking area: it hands the area's moves, enters and exits to the tracker.
@MainActor
private final class HoverArea: NSResponder {
    /// What reached the area.
    enum Event {
        /// A move or an enter.
        case moved
        /// An exit.
        case exited
    }

    /// Hears each event.
    var onEvent: (Event) -> Void = { _ in }

    /// The pointer entered the area.
    override func mouseEntered(with event: NSEvent) {
        onEvent(.moved)
    }

    /// The pointer moved in the area.
    override func mouseMoved(with event: NSEvent) {
        onEvent(.moved)
    }

    /// The pointer left the area.
    override func mouseExited(with event: NSEvent) {
        onEvent(.exited)
    }
}

/// The `hover` log category's lines for one container: each change of the hovered element, at info level, at most
/// `perSecond` lines a second (the rest counted and reported on the next line), with kinds and class names only.
@MainActor
final class HoverTrace {
    /// The most lines a second.
    static let perSecond = 4
    /// The container traced.
    private let container: HoverContainerKind
    /// The clock the lines a second are counted on.
    private let clock: any InstantClock
    /// When the current second of lines began.
    private var windowStart: ContinuousClock.Instant
    /// Lines written in the current second.
    private var written = 0
    /// Changes not written since the last line.
    private var skipped = 0

    /// A trace of `container`.
    init(container: HoverContainerKind, clock: any InstantClock) {
        self.container = container
        self.clock = clock
        windowStart = clock.now()
    }

    /// The hover changed to an element of `kind` after `cause`, the window's hit test at the pointer returning a view of
    /// class `hit`, the window key or not.
    func changed(to kind: HoverElementKind, cause: HoverCause, hit: String?, key: Bool) {
        let now = clock.now()
        if now - windowStart >= .seconds(1) {
            windowStart = now
            written = 0
        }
        guard written < Self.perSecond else {
            skipped += 1
            return
        }
        written += 1
        let skippedBefore = skipped
        skipped = 0
        let container = self.container
        let hitClass = HoverHitClass(name: hit)
        Log.hover.info(
            "\(cases: container) hover \(cases: kind) after \(cases: cause); hit \(hitClass, privacy: .public); key \(key, privacy: .public); \(skippedBefore, privacy: .public) changes skipped")
    }
}

/// The class of the view the window's hit test returned at the pointer, for the trace: a class name from the code
/// (AppKit's or Fabric's), never anything a person typed or a server sent, so it is safe to print.
struct HoverHitClass: PublicLogValue {
    /// The class name, nil when the hit test returned nothing.
    let name: String?

    /// The class name, or "nothing".
    var description: String {
        name ?? "nothing"
    }
}
