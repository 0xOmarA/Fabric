internal import AppKit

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
                self.close()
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

    /// Closes the old row when moving the viewport, the selection or window focus.
    func close() {
        gesture = nil
        row?.removeSwipe()
        row = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    /// Closes on ordinary presses while leaving the buttons under an open strip alone.
    func dismiss(onMouseDownAt point: CGPoint, in window: NSWindow?) {
        guard let row, let window, window === FormKit.window(of: row), let button = row.swipeButton(atWindowPoint: point),
              window.contentView?.hitTest(point) === button else {
            close()
            return
        }
    }

    /// Only the active strip installs a local monitor, and all events continue to their original target.
    private func watchClicks() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
                    self?.dismiss(onMouseDownAt: event.locationInWindow, in: event.window)
                } else {
                    self?.close()
                }
            }
            return event
        }
    }
}
