package import AppKit

/// A custom control whose press handlers return immediately, without starting AppKit mouse tracking.
@MainActor
package protocol SuiteNontrackingPress: AnyObject {}

/// A list row whose exposed controls and title the background-window driver can inspect.
@MainActor
package protocol SuiteSwipeRow: AnyObject {
    /// The title's real frame in row coordinates.
    var suiteSwipeTitleFrame: CGRect { get }
    /// The native buttons in the exposed action strip, if any.
    var suiteSwipeButtons: [NSButton] { get }
}

/// The in-app driver's input is dispatched in this call stack only. It doesn't make the window key.
@MainActor
private enum SuiteRowInputScope {
    /// Whether a guarded test-copy command is currently delivering its input.
    static var active = false

    /// Limits the exception to synchronous delivery of one driver input.
    static func deliver<Result>(_ input: () -> Result) -> Result {
        let previous = active
        active = true
        defer { active = previous }
        return input()
    }
}

extension SuiteDriverCommands {
    /// Lets a background test-copy window take these inputs without changing its actual key state.
    package static var isDeliveringRowInput: Bool { SuiteRowInputScope.active }

    /// Delivers precise horizontal wheel phases through the responder at a window point, without posting input.
    package static func swipeRow(at point: CGPoint, in window: NSWindow, distance: Int32) -> Bool {
        guard let hit = window.contentView?.hitTest(point) else { return false }
        let screenPoint = window.convertPoint(toScreen: point)
        let quartzPoint = CGPoint(x: screenPoint.x, y: CGDisplayBounds(CGMainDisplayID()).height - screenPoint.y)
        let phases: [(CGScrollPhase, Int32)] = [(.began, distance / 3), (.changed, distance - distance / 3), (.ended, 0)]
        return SuiteRowInputScope.deliver {
            for (phase, horizontal) in phases {
                guard let quartz = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: horizontal, wheel3: 0) else { return false }
                quartz.location = quartzPoint
                quartz.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
                guard let event = NSEvent(cgEvent: quartz) else { return false }
                hit.scrollWheel(with: event)
            }
            return true
        }
    }

    /// Checks AppKit's hit test, then delivers the native button's tracking release inside that same window.
    package static func clickRowButton(at point: CGPoint, in window: NSWindow) -> Bool {
        guard let button = window.contentView?.hitTest(point) as? NSButton, button.isEnabled else { return false }
        return SuiteRowInputScope.deliver {
            button.cell?.isHighlighted = true
            let sent = button.sendAction(button.action, to: button.target)
            button.cell?.highlight(false, withFrame: button.bounds, in: button)
            return sent
        }
    }

    /// Looks up the mounted row from the window hit, even when a button covers the middle of the row.
    static func swipeRowView(at point: CGPoint, in window: NSWindow) -> (NSView, any SuiteSwipeRow)? {
        guard let content = window.contentView, let hit = content.hitTest(point) else { return nil }
        return viewPath(from: content, to: hit).reversed().lazy.compactMap { view in
            (view as? any SuiteSwipeRow).map { (view, $0) }
        }.first
    }

    /// Reads the actual title and action frames together in the same window coordinates.
    static func swipeRowLook(_ view: NSView, _ row: any SuiteSwipeRow, in window: NSWindow) -> [String: Any] {
        window.contentView?.layoutSubtreeIfNeeded()
        let buttons = row.suiteSwipeButtons.map { button in
            ["title": button.title, "frame": rowInputBox(button.convert(button.bounds, to: nil))] as [String: Any]
        }
        return [
            "title": rowInputBox(view.convert(row.suiteSwipeTitleFrame, to: nil)),
            "row": rowInputBox(view.convert(view.bounds, to: nil)),
            "buttons": buttons,
            "key": window.isKeyWindow,
        ]
    }

    /// Asks the visible sidebar's installed cursor handler after a native arrow reset in the test process.
    /// The test keeps its window in the background and restores the previous cursor before returning.
    static func rowCursor(at point: CGPoint, on view: NSView, in window: NSWindow) -> String? {
        guard let scroll = view.enclosingScrollView,
              let area = scroll.trackingAreas.first(where: { $0.options.contains(.cursorUpdate) && $0.owner is NSViewController }),
              let responder = area.owner as? NSResponder,
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return nil }
        let previous = NSCursor.current
        defer { previous.set() }
        NSCursor.arrow.set()
        responder.cursorUpdate(with: event)
        return NSCursor.current == .pointingHand ? "pointingHand" : "other"
    }

    /// Converts an AppKit window rectangle to the driver's plain JSON number list.
    private static func rowInputBox(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map(Double.init)
    }
}
