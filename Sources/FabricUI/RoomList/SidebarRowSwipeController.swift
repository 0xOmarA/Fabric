internal import AppKit
internal import FabricCore

/// One gesture and one open action strip for a conversation list. Scroll and selection remain native AppKit operations.
@MainActor
final class SidebarRowSwipeController {
    /// The swipe direction in the row's writing order.
    private struct Gesture {
        /// Positive deltas open the leading edge in a left-to-right language.
        let sign: CGFloat
        /// Distance dragged toward the currently exposed edge.
        var distance: CGFloat
        /// Whether this gesture began on an already open strip.
        let wasOpen: Bool
    }

    /// The mounted row, held weakly so a recycled row cannot be kept alive here.
    private weak var row: RoomListRowView?
    /// A drag presently driving the row offset.
    private var gesture: Gesture?
    /// Detects a click outside the action strip without stealing it from its original destination.
    private var clickMonitor: Any?
    /// The swipe distance needed to settle at the action edge.
    private static let openFraction: CGFloat = 0.35

    /// Removes the local monitor if the list disappears while open.
    isolated deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    /// Starts or continues precise horizontal input on one visible room. Returns false for ordinary table scrolling.
    func track(horizontal: CGFloat, vertical: CGFloat, phase: NSEvent.Phase, in table: RoomListTableView, at index: Int,
               actions: (Int, NSTableView.RowActionEdge) -> [RowSwipe], perform: @escaping (RowSwipeKind, RoomListRowView) -> Void) -> Bool {
        if let current = gesture, let row {
            if phase.contains(.cancelled) {
                if current.wasOpen { row.revealSwipe(at: row.swipeWidth) } else { close() }
                gesture = nil
                return true
            }
            if phase.contains(.ended) {
                finish(current, on: row)
                return true
            }
            let distance = min(max(current.distance + horizontal * current.sign, 0), row.swipeWidth)
            gesture?.distance = distance
            row.revealSwipe(at: distance)
            return true
        }
        guard !phase.contains(.ended), !phase.contains(.cancelled), abs(horizontal) > abs(vertical), horizontal != 0 else {
            if vertical != 0 { close() }
            return false
        }
        guard index >= 0, let target = table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView else {
            return false
        }
        let mirrored = target.userInterfaceLayoutDirection == .rightToLeft
        let sign = (horizontal > 0 ? 1.0 : -1.0) * (mirrored ? -1.0 : 1.0)
        let edge: NSTableView.RowActionEdge = sign > 0 ? .leading : .trailing
        let actualSign: CGFloat = horizontal > 0 ? 1 : -1
        if target === row, let openEdge = target.swipeEdge {
            let rawSign: CGFloat = openEdge == edge ? actualSign : -actualSign
            gesture = Gesture(sign: rawSign, distance: target.swipeWidth, wasOpen: true)
        } else {
            close()
            let commands = actions(index, edge)
            guard !commands.isEmpty else { return false }
            row = target
            target.installSwipe(actions: commands, edge: edge) { [weak self, weak target] kind in
                guard let self, let target, self.row === target else { return }
                Log.ui.notice("swipe action performed")
                self.close("the action was performed")
                perform(kind, target)
            }
            gesture = Gesture(sign: actualSign, distance: 0, wasOpen: false)
            watchClicks()
        }
        guard let started = gesture else { return false }
        let distance = min(max(started.distance + horizontal * started.sign, 0), target.swipeWidth)
        gesture?.distance = distance
        target.revealSwipe(at: distance)
        if phase.isEmpty { finish(gesture ?? started, on: target) }
        return true
    }

    /// Snap to the action width or close. Even a full swipe never dispatches a command.
    private func finish(_ gesture: Gesture, on row: RoomListRowView) {
        self.gesture = nil
        if gesture.distance >= row.swipeWidth * Self.openFraction {
            row.revealSwipe(at: row.swipeWidth)
        } else {
            close()
        }
    }

    /// Closes the old row when moving the viewport, the selection or window focus; `reason` goes to the app's log while
    /// a strip is open, so a strip that closes under a click can be traced (the owner's report 6).
    func close(_ reason: StaticString = "other") {
        if row?.swipeActionsView != nil {
            Log.ui.notice("swipe strip closed: \(reason, privacy: .public)")
        }
        gesture = nil
        row?.removeSwipe()
        row = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    /// Closes on ordinary presses while leaving the buttons under an open strip alone.
    func dismiss(onMouseDown event: NSEvent) {
        guard let row, Self.pressesAction(event, on: row) else {
            if let row, let window = FormKit.window(of: row) {
                // What the monitor read, so a strip that closes under a press on its action can be traced.
                let located = event.locationInWindow
                let hit = window.contentView?.hitTest(event.window == nil ? window.convertPoint(fromScreen: located) : located)
                let hitName = hit.map { String(describing: type(of: $0)) } ?? "nothing"
                let pointer = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                Log.ui.notice(
                    "swipe press read: own window \(event.window === window, privacy: .public), no window \(event.window == nil, privacy: .public), at \(Int(located.x), privacy: .public),\(Int(located.y), privacy: .public), pointer \(Int(pointer.x), privacy: .public),\(Int(pointer.y), privacy: .public), hit \(hitName, privacy: .public), key \(window.isKeyWindow, privacy: .public)")
            }
            close("a press beside the actions")
            return
        }
        Log.ui.notice("swipe strip: a press on an action")
    }

    /// Whether the left mouse-down `event` lands on one of `row`'s exposed actions. A press posted to a window that is
    /// not key can come without its window (`event.window` nil), its location then in screen coordinates: it is read
    /// in the row's window (the owner's report 6: such a press closed the strip under the action it was pressing, and
    /// nothing happened).
    static func pressesAction(_ event: NSEvent, on row: RoomListRowView) -> Bool {
        guard let window = FormKit.window(of: row) else {
            return false
        }
        let point: CGPoint
        if let own = event.window {
            guard own === window else {
                return false
            }
            point = event.locationInWindow
        } else {
            point = window.convertPoint(fromScreen: event.locationInWindow)
        }
        guard let button = row.swipeButton(atWindowPoint: point) else {
            return false
        }
        return landsOn(button, of: row, hit: window.contentView?.hitTest(point))
    }

    /// Whether a press whose window hit `hit` lands on `button`, an exposed action of `row`: the hit is the button, or the
    /// table that holds the row. On a first click from another app that the action refuses (Leave, which others see, only
    /// brings the window forward), AppKit's table answers the hit for its row: the press is still on the action, and the
    /// strip stays for the next click (the owner's report 6: Leave took a second swipe). Anything else over the strip (a
    /// sheet, a menu) is a press beside it.
    static func landsOn(_ button: NSButton, of row: NSView, hit: NSView?) -> Bool {
        guard let hit else {
            return false
        }
        return hit === button || (hit is NSTableView && row.isDescendant(of: hit))
    }

    /// Only the active strip installs a local monitor, and all events continue to their original target.
    private func watchClicks() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
                    self?.dismiss(onMouseDown: event)
                } else {
                    self?.close("another button's press")
                }
            }
            return event
        }
    }
}
