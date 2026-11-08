internal import AppKit

/// Mouse gestures posted as system events to the HID event tap (needs the Accessibility grant), for the checks that
/// must act as a person's hand on a window's chrome: a drag on the title bar's empty part, a double click there. The
/// events go out one after another with the run loop turned between them, so the window server sees each as its own
/// event and moves or zooms the window as it would for a hand.
enum PointerEvents {
    /// The drag's steps from its start to its end.
    static let dragSteps = 12

    /// Posts `gesture` and answers `pointed` once its last event is out.
    static func post(_ gesture: PointerGesture) -> DriverResult {
        let start = CGPoint(x: gesture.x, y: gesture.y)
        switch gesture.kind {
        case .drag:
            send(.mouseMoved, at: start, clicks: 0)
            send(.leftMouseDown, at: start, clicks: 1)
            for step in 1...dragSteps {
                let share = CGFloat(step) / CGFloat(dragSteps)
                send(.leftMouseDragged, at: CGPoint(x: start.x + gesture.dx * share, y: start.y + gesture.dy * share), clicks: 1)
            }
            send(.leftMouseUp, at: CGPoint(x: start.x + gesture.dx, y: start.y + gesture.dy), clicks: 1)
        case .doubleClick:
            send(.mouseMoved, at: start, clicks: 0)
            for click in 1...2 {
                send(.leftMouseDown, at: start, clicks: click)
                send(.leftMouseUp, at: start, clicks: click)
            }
        }
        return .pointed
    }

    /// Posts one event of `type` at `point` with `clicks` as its click count, then lets the run loop turn for a frame.
    private static func send(_ type: CGEventType, at point: CGPoint, clicks: Int) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        if clicks > 0 {
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        }
        event?.post(tap: .cghidEventTap)
        Deadline.spin(for: .milliseconds(16))
    }
}
