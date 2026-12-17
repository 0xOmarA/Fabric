internal import AppKit

/// The isolated suite driver installs its pointer and focus replacements on the main thread,
/// once per process. The paired Objective-C methods have identical signatures. Enter and exit
/// events carry no user data and use the tracking area's identity as the tracking number.
@MainActor
enum SuiteDriverIsland {
    /// Exchanges the implementations of two instance methods of `type` (a metaclass for class methods); nothing when
    /// either is missing.
    static func exchange(_ type: AnyClass?, _ original: Selector, _ replacement: Selector) {
        guard let a = unsafe class_getInstanceMethod(type, original), let b = unsafe class_getInstanceMethod(type, replacement) else {
            return
        }
        unsafe method_exchangeImplementations(a, b)
    }

    /// An entered or exited event of `type` for `area` at `point` in `window`, with no user data.
    static func enterExitEvent(
        _ type: NSEvent.EventType, for area: NSTrackingArea, at point: CGPoint, in window: NSWindow, number: Int, timestamp: TimeInterval
    ) -> NSEvent? {
        // AppKit's own events carry their area this way, so `trackingArea` reads it back.
        unsafe NSEvent.enterExitEvent(
            with: type, location: point, modifierFlags: [], timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: number,
            trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil)
    }
}
