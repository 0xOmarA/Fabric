package import AppKit
internal import FabricCore
internal import FabricComponents
internal import FabricPresentation

/// Where the window's own hit test lands at a point: what a click there would reach.
package enum WindowHit {
    /// The view is in no window, so nothing can lie over it.
    case outsideWindow
    /// The window hits nothing there.
    case nothing
    /// The deepest view the window hits there.
    case view(NSView)
}

/// What a click at a point would reach, for the views that show a hover.
extension NSView {
    /// What a click at `point` (window coordinates) would reach in this view's window, by the window's hit test.
    package func windowHit(at point: CGPoint) -> WindowHit {
        guard let window = FormKit.window(of: self), let content = window.contentView else {
            return .outsideWindow
        }
        // Outside the emoji grid the next press only dismisses it. The
        // conversation behind it mustn't advertise actions it can't take.
        if let picker = EmojiPickerController.showing(in: window),
           !picker.pickerView.bounds.contains(picker.pickerView.convert(point, from: nil)) {
            return .nothing
        }
        HoverWork.hitTests += 1
        /* `hitTest` takes the point in the content view's superview, the window's frame view, which lies at the window's
           origin, unflipped and unscaled: a point in window coordinates is already in its coordinates. The content view
           itself may be flipped (the main window's `FieldView` is), so a point converted into it is not. */
        guard let hit = content.hitTest(point) else {
            return .nothing
        }
        return .view(hit)
    }

    /// Whether a click at `point` (window coordinates) would reach this view or a view inside it. This is the rule for
    /// hover: a view shows its hover only where a click would reach it, never under something that lies over it and
    /// takes the click (a modal's scrim, a floating bar, a card, a pill), which a tracking area alone cannot tell, as it
    /// fires from geometry whatever covers it. Outside a window nothing covers the view, so it is reached wherever the
    /// point is in its bounds. A caller that already has the window's hit at `point` passes it, and no second hit test
    /// runs.
    package func receivesClick(at point: CGPoint, given hit: WindowHit? = nil) -> Bool {
        switch hit ?? windowHit(at: point) {
        case .outsideWindow: bounds.contains(convert(point, from: nil))
        case .nothing: false
        case .view(let hit): hit.isDescendant(of: self)
        }
    }
}

/// What the hover costs, counted as it runs, for the tests that pin it: a hover may cost a few hit tests per pointer
/// move or scroll frame and redraw only what changed, whatever the number of rows loaded.
@MainActor
package enum HoverWork {
    /// Window hit tests the hover asked for.
    package static var hitTests = 0
    /// Hover looks that changed (a row's hover, a replies bar's, a bar cell's fill), each a redraw.
    package static var lookChanges = 0
    /// Row views the timeline's hover code walked.
    package static var rowVisits = 0

    /// Starts counting from zero.
    package static func reset() {
        hitTests = 0
        lookChanges = 0
        rowVisits = 0
    }
}

/// A view whose hover a `PointerHover` decides.
@MainActor
package protocol PointerHoverable: NSView {
    /// The view shows or drops its hover look.
    func pointerHoverChanged(_ hovered: Bool)
}

/// A view's hover by the rule of `receivesClick(at:)`: the view is hovered only where the pointer is over it and a click
/// there would reach it. It owns the view's one hover tracking area (enter, move and exit): on enter and on each move
/// the view is hovered where a click would reach it, so a modal's scrim, a card's layer or anything else lying over the
/// view and taking the click leaves it unhovered, and the first move once that goes hovers it again; on exit it is
/// not hovered. The view hears only changes (`PointerHoverable`), so nothing redraws while the answer stays the same; a
/// move costs one hit test of the window.
@MainActor
package final class PointerHover: NSResponder {
    /// When the area is active (`activeInKeyWindow`, `activeInActiveApp`).
    private let activity: NSTrackingArea.Options
    /// The view tracked, which hears the hover change.
    private weak var view: (any PointerHoverable)?
    /// The tracking area installed.
    private var area: NSTrackingArea?
    /// The reusable hover face and measured transition.
    private let feedback = ReachableHover()
    package var isHovered: Bool { feedback.isHovered }

    /// All individual tracking areas, excluding container-owned row trackers.
    private static let registered = NSHashTable<PointerHover>.weakObjects()
    /// Key changes and nested AppKit layout updates both invalidate the last hit.
    private static let windowUpdates = NotificationObservation(
        center: .default, duringPostOf: [
            NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didEndSheetNotification,
        ]
    ) { object in
        _ = (object as? NSWindow).map { refresh(in: $0) }
    }
    /// A sheet starts blocking the window before AppKit finishes attaching it.
    private static let sheetBegins = NotificationObservation(center: .default, duringPostOf: [NSWindow.willBeginSheetNotification]) { object in
        _ = (object as? NSWindow).map { refresh(in: $0, at: nil) }
    }

    /// Whether this adds the design's fill transition; a view that draws its own transition (the icon button's 80 ms)
    /// takes none.
    private let animates: Bool

    /// A hover active as `activity` says, adding the fill transition unless the view draws its own (`animates`).
    package init(activity: NSTrackingArea.Options = .activeInKeyWindow, animates: Bool = true) {
        self.activity = activity
        self.animates = animates
        super.init()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Installs the tracking area on `view` over its visible bounds, in place of the one installed before; call it from
    /// the view's `updateTrackingAreas`, or once when the view is built.
    package func install(on view: some PointerHoverable) {
        if let area, let previous = self.view {
            previous.removeTrackingArea(area)
        }
        self.view = view
        Self.registered.add(self)
        _ = Self.windowUpdates
        _ = Self.sheetBegins
        // AppKit tracks a pressed button on its cell, where the ordinary tracking area misses drag exits.
        if let button = view as? ContentButtonView {
            button.onPressDrag = { [weak self] event in
                guard let self, let view = self.view, event.windowNumber == FormKit.window(of: view)?.windowNumber else { return }
                self.follow(event)
            }
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, activity], owner: self)
        view.addTrackingArea(area)
        self.area = area
    }

    /// Tracks the pointer over `rect` of `host` too, in place of the rectangle given before: for a view whose click
    /// reaches beyond its bounds (a rail tab's label, `RailTileButton.reach`), so one hover covers all of it. The view is
    /// hovered there by the same rule, where a click would reach it.
    package func extend(over rect: CGRect, in host: NSView) {
        if let extra, let extraHost {
            extraHost.removeTrackingArea(extra)
        }
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .mouseMoved, activity], owner: self)
        host.addTrackingArea(area)
        extra = area
        extraHost = host
    }

    /// The tracking area of `extend(over:in:)`, if any.
    private var extra: NSTrackingArea?
    private weak var extraHost: NSView?

    /// Forgets the hover without telling the view, for a view reused for other content that drops its hover itself.
    package func reset() {
        feedback.reset(layer: view?.layer)
    }

    package override func mouseEntered(with event: NSEvent) {
        follow(event)
    }

    package override func mouseMoved(with event: NSEvent) {
        follow(event)
    }

    /// The pointer left the view or its extension: with an extension, hovered still only where a click at the new place
    /// would reach the view (from a rail tab's tile into its label, which the tile's click reaches); without one, the
    /// pointer left the only place the view is hovered, so it goes with no window hit test.
    package override func mouseExited(with event: NSEvent) {
        if extra == nil {
            set(false)
        } else {
            follow(event)
        }
    }

    /// Hovers the view where a click at the event's place would reach it.
    private func follow(_ event: NSEvent) {
        set(view?.receivesClick(at: event.locationInWindow) ?? false)
    }

    /// A content change in a window invalidates the point beneath its current pointer.
    package static func refresh(in window: NSWindow) {
        guard window.isVisible else {
            return
        }
        let localPoint = window.mouseLocationOutsideOfEventStream
        let isInWindow = window.contentView.map { $0.bounds.contains($0.convert(localPoint, from: nil)) } ?? false
        // A key window owns its AppKit pointer. The Window Server may report a different window number for an
        // overlay while the key window is already laying out the views beneath it.
        let hasReach = isInWindow && window.attachedSheet == nil
            && (window.isKeyWindow || NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber)
        let point = hasReach ? localPoint : nil
        refresh(in: window, at: point)
    }

    /// Refreshes the window's individual controls using one hit test. Tests supply a stationary position directly.
    package static func refresh(in window: NSWindow, at point: CGPoint?) {
        // The window is already known here. Asking each control to rediscover its window
        // walks every window and attached sheet on every frame, including for recycled views.
        guard let content = window.contentView else { return }
        let trackers = registered.allObjects.filter { tracker in
            tracker.view?.isDescendant(of: content) == true
        }
        guard !trackers.isEmpty else {
            return
        }
        let hit = point.flatMap { window.contentView?.windowHit(at: $0) }
        for tracker in trackers {
            guard let view = tracker.view, let point, let hit, tracker.isActive(in: window) else {
                tracker.set(false, invalidateCoveredLook: true)
                continue
            }
            let reached = view.receivesClick(at: point, given: hit)
            let overlaps = view.visibleRect.contains(view.convert(point, from: nil))
            tracker.set(reached, invalidateCoveredLook: overlaps)
        }
    }

    /// Uses the same inactivity policy as the tracking area.
    private func isActive(in window: NSWindow) -> Bool {
        if activity.contains(.activeAlways) {
            return true
        }
        if activity.contains(.activeInKeyWindow) {
            return window.isKeyWindow
        }
        return NSApp.isActive
    }

    /// Applies the new model and the design's 150 ms fill transition.
    private func set(_ hovered: Bool, invalidateCoveredLook: Bool = false) {
        guard let view else {
            return
        }
        feedback.update(
            reachable: hovered, invalidateCoveredLook: invalidateCoveredLook, fade: MotionToken.quick.seconds,
            layer: animates ? view.layer : nil,
            fadeContents: true, change: view.pointerHoverChanged)
        if !animates, invalidateCoveredLook, !hovered {
            // Something now covers the view: its own fade ends at once too.
            view.layer?.removeAnimation(forKey: ReachableHover.contentsAnimationKey)
        }
    }
}

/// A pointer shape the interface shows by its own decision.
package enum PointerShape: Sendable, Equatable {
    /// The arrow, over anything that is not a link.
    case arrow
    /// The pointing hand, over a link, a pill or a card a click opens, as Slack shows it.
    case pointingHand

    /// The system cursor of the shape.
    package var cursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        }
    }
}

/// The pointer shape a view shows by the rule of `receivesClick(at:)`: the view decides the shape for each point (the
/// pointing hand only over a link where a click would reach it, so never under a scrim, a card's layer or a hover bar
/// lying over it, which a cursor rect cannot tell), and this sets it when it changes, from the view's cursor update,
/// moves and exit. `show` sets the system cursor; a test replaces it to read the shapes, so no test sets the real one.
@MainActor
package final class PointerCursor {
    /// Shows a shape: the system cursor's `set()`, or a test's recorder.
    package var show: (PointerShape) -> Void = { $0.cursor.set() }
    /// The shape this view set last, nil while the pointer is not over the view.
    package private(set) var shown: PointerShape?

    /// A cursor that has shown nothing.
    package init() {}

    /// The pointer is over the view where the view decides `shape`: it shows, if it is not showing already.
    package func follow(_ shape: PointerShape) {
        guard shape != shown else {
            return
        }
        apply(shape)
    }

    /// Answers a native cursor update even if AppKit replaced the last shape this owner set.
    package func apply(_ shape: PointerShape) {
        shown = shape
        show(shape)
    }

    /// The pointer left the view: a hand the view set goes back to the arrow.
    package func leave() {
        if shown == .pointingHand {
            show(.arrow)
        }
        shown = nil
        holder = nil
    }

    /// The view that showed the shape, when views share one cursor (Settings' controls).
    private var holder: ObjectIdentifier?

    /// The pointer is over `holder`, one of the views sharing this cursor, where it decides `shape`.
    package func follow(_ shape: PointerShape, holder: AnyObject) {
        self.holder = ObjectIdentifier(holder)
        follow(shape)
    }

    /// The pointer left `holder`: the shape goes only while `holder` is the view that showed it, so the exit AppKit may
    /// send for one view after the enter of the next never takes the next view's hand away.
    package func leave(holder: AnyObject) {
        guard self.holder == nil || self.holder == ObjectIdentifier(holder) else {
            return
        }
        leave()
    }
}
