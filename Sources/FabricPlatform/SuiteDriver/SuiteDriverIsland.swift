internal import AppKit

/// FabricPlatform's unsafe island for the in-app driver's stand-in pointer, window focus and inventory (BB 1.6). Three
/// AppKit and Objective-C interfaces have no safe form on the toolchain: exchanging two methods' implementations
/// (`class_getInstanceMethod` and `method_exchangeImplementations`, whose `Method` is an opaque pointer), making an
/// entered or exited event (`NSEvent.enterExitEvent`, whose user data is a raw pointer), and reading the longest run
/// of a string's attributes (`attributes(at:longestEffectiveRange:in:)`, which writes the range through a pointer).
/// Each is held here behind a function that takes and returns plain Swift values.
///
/// Safety: every function runs on the main thread, and only from the suite driver's `pointer`, `key-look` and
/// `inventory` commands, which only the socket of a started `SuiteDriverListener` answers (the suite gate: the suite
/// mark, an identifier no person runs, a data root of its own); a person's copy never calls them. `exchange` swaps two
/// methods of the same class whose Objective-C signatures match (each `suite…` replacement is declared beside its
/// original with the original's exact signature), once per launch, and the replacement calls the original's
/// implementation, so a reading nobody stands in for is AppKit's own. The event carries no user data. The range is
/// written into a local value inside the call and returned by value. No pointer outlives a call.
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

    /// The attributes of `text` at `index` and the longest range from `index` to its end that they run over.
    nonisolated static func attributes(of text: NSAttributedString, at index: Int) -> (attributes: [NSAttributedString.Key: Any], range: NSRange) {
        var range = NSRange(location: 0, length: 0)
        let attributes = unsafe text.attributes(at: index, longestEffectiveRange: &range, in: NSRange(location: index, length: text.length - index))
        return (attributes, range)
    }
}
