package import AppKit
internal import Foundation

/// The menu a control carries, taken without putting it on screen: a test copy is never the frontmost application,
/// and in that state macOS closes a pop-up or context menu by itself or never shows its items to an outside client.
/// The acceptance driver's in-app backend reads the menu AppKit itself would show for the element, as AppKit finds it:
/// a pop-up button's menu, a view's `menu`, or the menu its `menu(for:)` gives for a right click at the element's
/// centre (an event made for the call and never posted), on the view and then its superviews. The app's own code then
/// brings the items up to date (`menuNeedsUpdate(_:)`, `update()`, which validates each item against its target), and
/// an item is performed with `performActionForItem(at:)`, the call AppKit makes when a person picks it.
///
/// A menu a control builds in its action and shows with `popUp(positioning:at:in:)` exists only while it tracks, and
/// an application that is not frontmost cannot leave that tracking (measured: neither `cancelTracking` nor an Escape
/// or a click posted to the application ends it). So in a test copy, where this driver listens, such a menu is not
/// popped up: the presenter keeps it (`BuiltMenus`) and it is read and picked here like a menu the control carries,
/// the last one built below the element's view.
@MainActor
package enum MenuCapture {
    /// The menu AppKit would show for `element`, drawn in one of `windows`, or nil when it carries none.
    package static func menu(of element: AccessibilityElement, in windows: [NSWindow]) -> NSMenu? {
        let drawn = views(of: element, in: windows)
        guard let (first, window) = drawn.first else {
            return nil
        }
        if let popUp = first as? NSPopUpButton {
            return popUp.menu
        }
        let click = rightClick(at: centre(of: element, in: first, window: window), in: window)
        for (candidate, _) in drawn {
            if let built = BuiltMenus.menu(builtFor: candidate) {
                return built
            }
            if let menu = candidate.menu {
                return menu
            }
            if let click, let menu = candidate.menu(for: click) {
                return menu
            }
        }
        return nil
    }

    /// Lets the app's own code bring `menu` up to date, as AppKit does before it shows it: its delegate's
    /// `menuNeedsUpdate(_:)`, then `update()`, which validates every item against its target.
    package static func validate(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
    }

    struct Refusal: Error {
        let status: Int32
        let reason: String
    }

    /// Walk a validated menu, keeping the actual owning menu alive until the action runs.
    static func item(_ titles: [String], in menu: NSMenu) throws(Refusal) -> (NSMenu, NSMenuItem) {
        var owner = menu
        for (index, title) in titles.enumerated() {
            guard let item = owner.items.first(where: { $0.title == title && !$0.isHidden && !$0.isSeparatorItem }) else {
                throw Refusal(status: 3, reason: "no menu item \(title); found \(shown(in: owner))")
            }
            guard item.isEnabled else {
                throw Refusal(status: 4, reason: "the menu item \(title) is disabled")
            }
            if index == titles.count - 1 { return (owner, item) }
            guard let next = item.submenu else {
                throw Refusal(status: 3, reason: "the menu item \(title) has no submenu")
            }
            validate(next)
            owner = next
        }
        throw Refusal(status: 64, reason: "no item named")
    }

    static func shown(in menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
    }

    /// The views that draw `element` and its accessibility ancestors, nearest first, with their windows: for each, the
    /// element itself when it is a view, or the control whose cell it is.
    static func views(of element: AccessibilityElement, in windows: [NSWindow]) -> [(NSView, NSWindow)] {
        var found: [(NSView, NSWindow)] = []
        var current: AccessibilityElement? = element
        while let candidate = current, !(candidate.object is NSWindow) {
            for window in windows {
                if let content = window.contentView, let view = drawing(candidate.object, in: content), !found.contains(where: { $0.0 === view }) {
                    found.append((view, window))
                }
            }
            current = candidate.rawParent
        }
        return found
    }

    /// The view below `view` that is `object` or whose cell it is.
    static func drawing(_ object: NSObject, in view: NSView) -> NSView? {
        if view === object {
            return view
        }
        if let control = view as? NSControl, control.cell === object {
            return control
        }
        for sub in view.subviews {
            if let found = drawing(object, in: sub) {
                return found
            }
        }
        return nil
    }

    /// The centre of `element`'s frame in `window`, or `view`'s own centre when the element has no frame.
    static func centre(of element: AccessibilityElement, in view: NSView, window: NSWindow) -> NSPoint {
        guard let frame = element.frame, frame.width > 0, frame.height > 0 else {
            return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }
        return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    }

    /// A right-mouse-down at `point` of `window`, made for `menu(for:)` and never posted.
    static func rightClick(at point: NSPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)
    }
}
