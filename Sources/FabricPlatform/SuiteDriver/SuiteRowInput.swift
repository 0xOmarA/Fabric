package import AppKit

extension SuiteDriverCommands {
    /// Delivers precise horizontal wheel phases through the responder at a window point, without posting input.
    package static func swipeRow(at point: CGPoint, in window: NSWindow, distance: Int32) -> Bool {
        guard let hit = window.contentView?.hitTest(point) else { return false }
        let screenPoint = window.convertPoint(toScreen: point)
        let quartzPoint = CGPoint(x: screenPoint.x, y: CGDisplayBounds(CGMainDisplayID()).height - screenPoint.y)
        let phases: [(CGScrollPhase, Int32)] = [(.began, distance / 3), (.changed, distance - distance / 3), (.ended, 0)]
        for (phase, horizontal) in phases {
            guard let quartz = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: horizontal, wheel3: 0) else { return false }
            quartz.location = quartzPoint
            quartz.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            guard let event = NSEvent(cgEvent: quartz) else { return false }
            hit.scrollWheel(with: event)
        }
        return true
    }

    /// Checks AppKit's hit test, then delivers the native button's tracking release inside that same window.
    package static func clickRowButton(at point: CGPoint, in window: NSWindow) -> Bool {
        guard let button = window.contentView?.hitTest(point) as? NSButton, window.isKeyWindow, button.isEnabled else { return false }
        button.cell?.isHighlighted = true
        let sent = button.sendAction(button.action, to: button.target)
        button.cell?.highlight(false, withFrame: button.bounds, in: button)
        return sent
    }
}
