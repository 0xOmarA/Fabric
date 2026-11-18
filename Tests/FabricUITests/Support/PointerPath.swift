import AppKit
import Testing

/// A pointer moved through a window in-process, as AppKit tracks it, for tests of what reacts to the pointer through a
/// path of points rather than one hover setter at a time. Nothing reaches the screen or the real pointer: every event is
/// a value handed to the views' own handlers.
///
/// At each point the shown views' tracking areas are measured as AppKit measures them: each `mouseEnteredAndExited` or
/// `mouseMoved` area over its rect or, with `inVisibleRect`, over the view's bounds, clipped to what shows of the view
/// (its nearest scroll view's clip view and the window's content). A window that never showed reports every view's
/// visible rect as the whole window, so the clip is measured here. Then each area the pointer left gets `mouseExited`,
/// each it entered gets `mouseEntered`, the exits and enters in `order` (AppKit promises neither), and each
/// `mouseMoved` area the point is in gets `mouseMoved`. Areas sit on views, not on what covers them: a view under a
/// sibling still gets its events, as on screen.
///
/// What it does not model, so a test of these needs another way:
/// - menus: a system menu's tracking loop (`NSMenu.popUp`) takes the pointer events while it shows;
/// - cursor rects, `cursorUpdate` and tooltips;
/// - the `activeInKeyWindow` / `activeInActiveApp` options: every area is treated as active;
/// - views moving under a still pointer: AppKit sends the resulting enter and exit when the pointer next moves, which
///   `settle()` stands for; a component that re-decides its hover on a scroll reads its own pointer source, set by the
///   test;
/// - areas of views inside two nested scroll views are clipped by the nearest one only.
@MainActor
final class PointerPath {
    /// The order a pointer move's exit and enter events arrive in. AppKit gives no promise, so a test runs both.
    enum Order: CaseIterable, CustomStringConvertible {
        /// The areas left first.
        case exitsFirst
        /// The areas entered first.
        case entersFirst

        var description: String {
            switch self {
            case .exitsFirst: "exits first"
            case .entersFirst: "enters first"
            }
        }
    }

    /// The window the pointer moves in.
    let window: NSWindow
    /// The order of each move's exits and enters.
    let order: Order
    /// Where the pointer is, in window coordinates; nil before its first move.
    private(set) var location: CGPoint?
    /// The areas that hold the pointer.
    private var inside: Set<AreaKey> = []

    /// A pointer in `window`, outside it until it first moves.
    init(window: NSWindow, order: Order = .exitsFirst) {
        self.window = window
        self.order = order
    }

    /// Moves the pointer to `point` (window coordinates).
    func move(to point: CGPoint) {
        location = point
        let areas = trackedAreas()
        let now = Set(areas.filter { $0.enterExit && $0.rect.contains(point) }.map(\.key))
        let exited = areas.filter { $0.enterExit && inside.contains($0.key) && !now.contains($0.key) }
        let entered = areas.filter { $0.enterExit && !inside.contains($0.key) && now.contains($0.key) }
        inside = now
        let exits = {
            for area in exited {
                if let event = self.event(at: point) {
                    area.owner.mouseExited(with: event)
                }
            }
        }
        let enters = {
            for area in entered {
                if let event = self.event(at: point) {
                    area.owner.mouseEntered(with: event)
                }
            }
        }
        switch order {
        case .exitsFirst:
            exits()
            enters()
        case .entersFirst:
            enters()
            exits()
        }
        for area in areas where area.moved && area.rect.contains(point) {
            if let event = event(at: point) {
                area.owner.mouseMoved(with: event)
            }
        }
        window.layoutIfNeeded()
    }

    /// Moves the pointer along `points`, in order.
    func move(through points: [CGPoint]) {
        points.forEach(move(to:))
    }

    /// The events AppKit sends once the views moved under a pointer that did not (a scroll, a layout), when the pointer
    /// next moves: the move to where it already is.
    func settle() {
        if let location {
            move(to: location)
        }
    }

    /// The events of a scroll under a still pointer as the owner saw AppKit send them (report of 2026-11-16): each area
    /// that comes under the pointer gets `mouseEntered`, and an area the rows carried away gets no `mouseExited`, since
    /// AppKit drops the inside state of an area a view replaces in `updateTrackingAreas` while the visible rect changes.
    /// A look that waits for its exit keeps it; only a look that follows the pointer itself goes.
    func scrolled() {
        guard let point = location else {
            return
        }
        let areas = trackedAreas()
        let now = Set(areas.filter { $0.enterExit && $0.rect.contains(point) }.map(\.key))
        let entered = areas.filter { $0.enterExit && !inside.contains($0.key) && now.contains($0.key) }
        inside = now
        for area in entered {
            if let event = event(at: point) {
                area.owner.mouseEntered(with: event)
            }
        }
        window.layoutIfNeeded()
    }

    /// The deepest view the window hits at `point` (window coordinates), as a click there reaches it.
    func view(at point: CGPoint) -> NSView? {
        guard let content = window.contentView else {
            return nil
        }
        // `hitTest` takes the point in the content view's superview, the window's frame view, which lies at the window's
        // origin, unflipped: a point in window coordinates is already in its coordinates, whether the content is flipped
        // or not.
        return content.hitTest(point)
    }

    /// Presses at `point` (window coordinates) and returns what the press reached: a control the window hits there is
    /// clicked (`performClick`, which sends its action as a click does, without a tracking loop); any other view gets a
    /// mouse down and a mouse up at the point. The pointer moves there first.
    @discardableResult
    func press(at point: CGPoint) -> NSView? {
        move(to: point)
        guard let hit = view(at: point) else {
            return nil
        }
        if let control = hit as? NSControl {
            control.performClick(nil)
        } else {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = event(at: point, type: type, clicks: 1) else {
                    continue
                }
                if type == .leftMouseDown {
                    hit.mouseDown(with: event)
                } else {
                    hit.mouseUp(with: event)
                }
            }
        }
        window.layoutIfNeeded()
        return hit
    }

    /// One tracking area as AppKit measures it now.
    private struct Area {
        /// The area's view and owner.
        let key: AreaKey
        /// Who gets its events.
        let owner: NSResponder
        /// Its rect in window coordinates, clipped to what shows.
        let rect: CGRect
        /// Whether it sends enter and exit.
        let enterExit: Bool
        /// Whether it sends moves.
        let moved: Bool
    }

    /// An area's identity across moves: its view and owner, as a view replaces its area object in
    /// `updateTrackingAreas` while the area stays the same.
    private struct AreaKey: Hashable {
        let view: ObjectIdentifier
        let owner: ObjectIdentifier
    }

    /// Every shown view's tracking areas, as AppKit measures them now.
    private func trackedAreas() -> [Area] {
        guard let content = window.contentView else {
            return []
        }
        let shown = content.convert(content.bounds, to: nil)
        var found: [Area] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else {
                return
            }
            view.updateTrackingAreas()
            for area in view.trackingAreas {
                let enterExit = area.options.contains(.mouseEnteredAndExited)
                let moved = area.options.contains(.mouseMoved)
                guard enterExit || moved, let owner = area.owner as? NSResponder else {
                    continue
                }
                var rect = view.convert(area.options.contains(.inVisibleRect) ? view.bounds : area.rect, to: nil)
                if let clip = view.enclosingScrollView?.contentView {
                    rect = rect.intersection(clip.convert(clip.bounds, to: nil))
                }
                rect = rect.intersection(shown)
                if !rect.isEmpty {
                    let key = AreaKey(view: ObjectIdentifier(view), owner: ObjectIdentifier(owner))
                    found.append(Area(key: key, owner: owner, rect: rect, enterExit: enterExit, moved: moved))
                }
            }
            view.subviews.forEach(visit)
        }
        visit(content)
        return found
    }

    /// An event of `type` at `point`. Enter, exit and move handlers get a mouse-moved event, which carries the
    /// location they read (an enter-exit event's constructor takes a raw pointer of user data).
    private func event(at point: CGPoint, type: NSEvent.EventType = .mouseMoved, clicks: Int = 0) -> NSEvent? {
        let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)
        if event == nil {
            Issue.record("no \(type) event at \(point)")
        }
        return event
    }
}
