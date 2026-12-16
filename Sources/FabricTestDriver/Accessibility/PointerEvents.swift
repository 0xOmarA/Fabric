internal import AppKit
internal import FabricTestChannel

/// Mouse gestures for the checks that must act as a hand on a window's chrome (a drag on the title bar's empty part, a
/// double click there), delivered to the process whose window is under the gesture's start and to no other: never to
/// the window server's input stream, where they would land in whatever app the person uses and move the person's
/// pointer. Only a window of the platform suite's scratch bundle takes them (`WindowCapture.capturableOwner`, the bundle
/// whose windows the driver also captures); a gesture over any other app's window is refused before anything is
/// delivered. The events go out one after another with the run loop turned between them, so the process sees each as
/// its own event (needs the Accessibility grant).
enum PointerEvents {
    /// The drag's steps from its start to its end.
    static let dragSteps = 12

    /// Delivers `gesture` to the scratch bundle's process under its start and answers `pointed` once its last event is
    /// out; `failed` when the window there belongs to another application or none.
    static func post(_ gesture: PointerGesture) -> DriverResult {
        let start = CGPoint(x: gesture.x, y: gesture.y)
        guard let target = owner(at: start) else {
            return .failed(
                reason: "no window of \(WindowCapture.capturableOwner) is under \(start.x), \(start.y); a gesture goes to that bundle's process alone")
        }
        switch gesture.kind {
        case .drag:
            send(.mouseMoved, at: start, clicks: 0, to: target)
            send(.leftMouseDown, at: start, clicks: 1, to: target)
            for step in 1...dragSteps {
                let share = CGFloat(step) / CGFloat(dragSteps)
                send(.leftMouseDragged, at: CGPoint(x: start.x + gesture.dx * share, y: start.y + gesture.dy * share), clicks: 1, to: target)
            }
            send(.leftMouseUp, at: CGPoint(x: start.x + gesture.dx, y: start.y + gesture.dy), clicks: 1, to: target)
        case .doubleClick:
            send(.mouseMoved, at: start, clicks: 0, to: target)
            for click in 1...2 {
                send(.leftMouseDown, at: start, clicks: click, to: target)
                send(.leftMouseUp, at: start, clicks: click, to: target)
            }
        }
        return .pointed
    }

    /// The process of the scratch bundle whose element is drawn at `point`, nil when another application's is or none.
    private static func owner(at point: CGPoint) -> pid_t? {
        guard let element = AccessibilityCalls.element(at: point), let pid = AccessibilityCalls.pid(of: element),
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == WindowCapture.capturableOwner
        else {
            return nil
        }
        return pid
    }

    /// Delivers one event of `type` at `point` with `clicks` as its click count to the process `pid`, then lets the run
    /// loop turn for a frame.
    private static func send(_ type: CGEventType, at point: CGPoint, clicks: Int, to pid: pid_t) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        if clicks > 0 {
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        }
        event?.postToPid(pid)
        Deadline.spin(for: .milliseconds(16))
    }
}
