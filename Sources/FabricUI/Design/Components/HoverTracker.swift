package import AppKit
internal import FabricCore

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
    /// Hears the answer change, with the old answer and the new; the container sets it.
    package var changed: (Element?, Element?) -> Void = { _, _ in }
    /// A card can acknowledge the pointer immediately and reserve its
    /// secondary controls for a pause or a direct approach to the buttons.
    package var nearActions: ((Element, CGPoint) -> Bool)?
    package var offerActions: ((Element) -> Void)?
    package private(set) var offered: Element?
    private var visit = 0
    /// The tracking area's owner.
    private let area = HoverArea()
    private var installed: NSTrackingArea?
    /// The window and app notifications followed.
    private var observations: [NotificationObservation] = []
    /// The window those observations follow.
    private weak var observedWindow: NSWindow?

    package init() {
        area.onEvent = { [weak self] event in self?.recompute(event) }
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

    /// Layout and scrolling can change the target without any pointer event.
    package func recompute(_ event: HoverEvent? = nil) {
        // A collection can install its tracking area in loadView, before it has
        // a window, or move between hosts without installing a new area.
        if let view { observe(FormKit.window(of: view)) }
        var point = event == .exit ? nil : pointerLocation()
        if let location = point, (observedWindow as? ShellWindow)?.pointerIsParked(at: location) == true { point = nil }
        if event == .exit || (event == .move && point != parkedPointer) { parkedPointer = nil }
        let next = parkedPointer == nil ? point.flatMap { point in inside(point) ? element(point) : nil } : nil
        let didMove = pointerMoved != nil && event == .move && point != nil && point != lastPoint
        if pointerMoved != nil, let point { lastPoint = point }
        defer {
            if didMove { pointerMoved?(next) }
        }
        let entered = next != current
        if entered {
            let old = current
            current = next
            visit &+= 1
            offered = nil
            changed(old, next)
        }
        guard let next, next != offered, let point, let offerActions else { return }
        if nearActions?(next, point) == true {
            offered = next
            offerActions(next)
        } else if entered {
            HoverDelay.schedule(0.16) { [weak self, visit] in
                guard let self, self.visit == visit, self.offered == nil else { return }
                self.recompute()
                guard self.visit == visit, self.offered == nil, let item = self.current else { return }
                self.offered = item
                self.offerActions?(item)
            }
        }
    }

    /// Hide the pointer affordances during keyboard navigation. Moving even within the original
    /// row should bring them back, but an automatic scroll or a stationary mouse-enter should not.
    package func pauseUntilPointerMoves() {
        guard let point = pointerLocation(), inside(point) else { return }
        parkedPointer = point
        recompute()
    }

    /// Forgets the answer without telling the container, for a container that drops every look itself (a reload).
    package func forget() {
        visit &+= 1
        offered = nil
        current = nil
        lastPoint = nil
        parkedPointer = nil
    }

    /// Where the pointer is, in window coordinates: the test's source, else the window's own pointer while the window
    /// shows, has no sheet attached and is the window under the pointer.
    func pointerLocation() -> CGPoint? {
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
            (window.map { [NotificationObservation(center: .default, names: windowNames, object: $0, delivery: .duringPost) { [weak self] in self?.recompute() }] } ?? [])
            + [
                NotificationObservation(
                    center: .default, names: [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification], object: nil, delivery: .duringPost
                ) { [weak self] in self?.recompute() }
            ]
    }
}

/// A view that shows a hover look its container's tracker decides.
@MainActor
package protocol HoverLook: NSView {
    /// Shows or drops the hover look.
    func showHover(_ on: Bool)
}

nonisolated package enum HoverEvent: Sendable {
    case move
    case exit
}

/// The owner of a tracker's tracking area: it hands the area's moves, enters and exits to the tracker.
@MainActor
private final class HoverArea: NSResponder {
    var onEvent: (HoverEvent) -> Void = { _ in }

    /// The pointer entered the area.
    override func mouseEntered(with event: NSEvent) {
        onEvent(.move)
    }

    /// The pointer moved in the area.
    override func mouseMoved(with event: NSEvent) {
        onEvent(.move)
    }

    /// The pointer left the area.
    override func mouseExited(with event: NSEvent) {
        onEvent(.exit)
    }
}
