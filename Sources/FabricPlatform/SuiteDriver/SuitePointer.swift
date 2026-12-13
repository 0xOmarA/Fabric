package import AppKit

/// A pointer and a window focus that exist only inside a test copy, so its hover and active-window looks can be drawn
/// and pictured while the copy stays in the background and the person's own pointer and keyboard are never touched.
///
/// `hover` moves a stand-in pointer onto a window point. Every tracking area of the window's views is told as the
/// window server would tell it: entered when the point comes inside its rectangle, exited when the point leaves, moved
/// while inside for areas that ask for it. While a stand-in pointer is set, `NSWindow.mouseLocationOutsideOfEventStream`
/// of that window and `NSEvent.mouseLocation` read the stand-in, so code that asks where the pointer is agrees with the
/// events it was sent. `leave` exits every entered area and gives the real pointer back.
///
/// `keyLook` makes one window read as the key and main window of an active app (`isKeyWindow`, `isMainWindow`,
/// `NSApplication.isActive`) and posts the notifications that announce it, so views draw their active look. Nothing is
/// activated: the window server still sees a background app, and keyboard focus stays with the person.
@MainActor
package enum SuitePointer {
    /// The window the stand-in pointer is in, and its point in that window's coordinates.
    private(set) static weak var pointerWindow: NSWindow?
    private(set) static var pointerPoint = CGPoint.zero
    /// The window that reads as key while `keyLook` is on.
    private(set) static weak var keyWindow: NSWindow?
    /// Controls often replace their tracking area during layout. Replacing the object under
    /// the same pointer is not a new visit to the control.
    private struct AreaKey: Hashable {
        /// Identity of the view hosting the simulated tracking region.
        let view: ObjectIdentifier
        /// Distinguishes tracking owners that share the same host view.
        let owner: ObjectIdentifier
        /// Disambiguates multiple tracking areas in the same view.
        let index: Int
    }
    /// Regions entered by the last pointer move, retained to deliver matching exits.
    private static var entered: [AreaKey: (area: NSTrackingArea, view: NSView)] = [:]
    /// The number given to each stand-in event.
    private static var eventNumber = 0

    /// The stand-in pointer's point in `window`, when it is in that window.
    package static func point(in window: NSWindow) -> CGPoint? {
        pointerWindow === window ? pointerPoint : nil
    }

    /// Moves the stand-in pointer to `point` (window coordinates) in `window` and tells the tracking areas. Answers the
    /// views whose areas were entered, exited and moved over.
    package static func hover(at point: CGPoint, in window: NSWindow) -> [String: Any] {
        installReplacements()
        if pointerWindow !== window { _ = leave() }
        pointerWindow = window
        pointerPoint = point
        var now: [AreaKey: (area: NSTrackingArea, view: NSView)] = [:]
        var moved: [NSTrackingArea] = []
        let shown = views(of: window)
        // A background window gets no mouse events, which is when AppKit asks views for their areas.
        for view in shown { view.updateTrackingAreas() }
        for view in shown {
            for (index, area) in view.trackingAreas.enumerated() {
                // An unclipped view can report its entire parent as visible. Only track its own
                // visible bounds. Explicit tracking areas may intentionally reach further.
                let rect = area.options.contains(.inVisibleRect) ? view.bounds.intersection(view.visibleRect) : area.rect
                guard view.convert(rect, to: nil).contains(point) else { continue }
                if area.options.contains(.mouseEnteredAndExited), let owner = area.owner as? NSResponder {
                    let key = AreaKey(view: ObjectIdentifier(view), owner: ObjectIdentifier(owner), index: index)
                    now[key] = (area, view)
                }
                if area.options.contains(.mouseMoved) { moved.append(area) }
            }
        }
        let exited = entered.filter { now[$0.key] == nil }.map(\.value)
        let arrived = now.filter { entered[$0.key] == nil }.map(\.value)
        entered = now
        for (area, view) in exited { send(.mouseExited, area: area, view: view, at: point, in: window) }
        for (area, view) in arrived { send(.mouseEntered, area: area, view: view, at: point, in: window) }
        for area in moved { send(.mouseMoved, area: area, view: nil, at: point, in: window) }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return ["point": [point.x, point.y], "exited": names(exited.map(\.view)), "entered": names(arrived.map(\.view)),
                "moved": moved.count]
    }

    /// Takes the stand-in pointer out of its window: every entered area exits, and the real pointer counts again.
    package static func leave() -> [String: Any] {
        let exited = Array(entered.values)
        if let window = pointerWindow {
            let outside = CGPoint(x: -10_000, y: -10_000)
            pointerPoint = outside
            for (area, view) in exited { send(.mouseExited, area: area, view: view, at: outside, in: window) }
            window.displayIfNeeded()
        }
        entered = [:]
        pointerWindow = nil
        return ["exited": names(exited.map(\.view))]
    }

    /// Makes `window` read as the key and main window of an active app, or, given nil, stops it.
    package static func keyLook(_ window: NSWindow?) {
        installReplacements()
        let previous = keyWindow
        keyWindow = window
        let center = NotificationCenter.default
        if let previous, previous !== window {
            center.post(name: NSWindow.didResignKeyNotification, object: previous)
            center.post(name: NSWindow.didResignMainNotification, object: previous)
            redraw(previous)
        }
        if let window {
            center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            center.post(name: NSWindow.didBecomeMainNotification, object: window)
            center.post(name: NSWindow.didBecomeKeyNotification, object: window)
            redraw(window)
        } else if previous != nil {
            center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        }
    }

    // MARK: - Events

    private static func send(_ type: NSEvent.EventType, area: NSTrackingArea, view: NSView?, at point: CGPoint, in window: NSWindow) {
        eventNumber += 1
        let event: NSEvent?
        if type == .mouseMoved {
            event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 0, pressure: 0)
        } else {
            event = SuiteDriverIsland.enterExitEvent(type, for: area, at: point, in: window, number: eventNumber, timestamp: ProcessInfo.processInfo.systemUptime)
        }
        guard let event, let owner = area.owner as? NSResponder else { return }
        switch type {
        case .mouseEntered: owner.mouseEntered(with: event)
        case .mouseExited: owner.mouseExited(with: event)
        default: owner.mouseMoved(with: event)
        }
    }

    // MARK: - Views

    /// Every view of the window, the frame view's included, that is shown.
    private static func views(of window: NSWindow) -> [NSView] {
        guard let root = SuitePicture.frameView(of: window) else { return [] }
        var found: [NSView] = []
        var stack = [root]
        while let view = stack.popLast() {
            guard !view.isHidden, view.alphaValue > 0 else { continue }
            found.append(view)
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    private static func names(_ views: [NSView]) -> [String] {
        views.map { view in
            let label = view.accessibilityLabel() ?? view.accessibilityIdentifier()
            return String(describing: type(of: view)) + (label.isEmpty ? "" : " \(label)")
        }
    }

    private static func redraw(_ window: NSWindow) {
        guard let root = SuitePicture.frameView(of: window) else { return }
        var stack = [root]
        while let view = stack.popLast() {
            view.needsDisplay = true
            view.viewDidChangeEffectiveAppearance()
            stack.append(contentsOf: view.subviews)
        }
        window.displayIfNeeded()
    }

    // MARK: - Replacements

    private static var installed = false

    /// Swaps in the readings above once: each falls back to AppKit's own while no stand-in applies.
    private static func installReplacements() {
        guard !installed else { return }
        installed = true
        exchange(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), #selector(NSWindow.suiteIsKeyWindow))
        exchange(NSWindow.self, #selector(getter: NSWindow.isMainWindow), #selector(NSWindow.suiteIsMainWindow))
        exchange(NSWindow.self, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream), #selector(NSWindow.suiteMouseLocationOutsideOfEventStream))
        exchange(NSApplication.self, #selector(getter: NSApplication.isActive), #selector(NSApplication.suiteIsActive))
        exchange(object_getClass(NSEvent.self), #selector(getter: NSEvent.mouseLocation), #selector(NSEvent.suiteMouseLocation))
        exchange(object_getClass(NSWindow.self), #selector(NSWindow.windowNumber(at:belowWindowWithWindowNumber:)),
                 #selector(NSWindow.suiteWindowNumber(at:belowWindowWithWindowNumber:)))
    }

    /// Exchanges two instance methods of `type` (a metaclass for class methods).
    private static func exchange(_ type: AnyClass?, _ original: Selector, _ replacement: Selector) {
        SuiteDriverIsland.exchange(type, original, replacement)
    }
}

// After the exchange each `suite…` method runs AppKit's original, so calling it from the replacement reads AppKit.
extension NSWindow {
    @objc dynamic func suiteIsKeyWindow() -> Bool {
        SuitePointer.keyWindow === self || suiteIsKeyWindow()
    }

    @objc dynamic func suiteIsMainWindow() -> Bool {
        SuitePointer.keyWindow === self || suiteIsMainWindow()
    }

    /// The stand-in's window is the one under the stand-in, whatever the window server has on top there.
    @objc dynamic class func suiteWindowNumber(at point: CGPoint, belowWindowWithWindowNumber number: Int) -> Int {
        guard Thread.isMainThread, number == 0 else { return suiteWindowNumber(at: point, belowWindowWithWindowNumber: number) }
        let standIn = MainActor.assumeIsolated { SuitePointer.pointerWindow?.windowNumber }
        return standIn ?? suiteWindowNumber(at: point, belowWindowWithWindowNumber: number)
    }

    @objc dynamic func suiteMouseLocationOutsideOfEventStream() -> CGPoint {
        SuitePointer.point(in: self) ?? suiteMouseLocationOutsideOfEventStream()
    }
}

extension NSApplication {
    @objc dynamic func suiteIsActive() -> Bool {
        SuitePointer.keyWindow != nil || suiteIsActive()
    }
}

extension NSEvent {
    @objc dynamic class func suiteMouseLocation() -> CGPoint {
        guard Thread.isMainThread else { return suiteMouseLocation() }
        let standIn = MainActor.assumeIsolated { () -> CGPoint? in
            SuitePointer.pointerWindow.map { $0.convertPoint(toScreen: SuitePointer.pointerPoint) }
        }
        return standIn ?? suiteMouseLocation()
    }
}
