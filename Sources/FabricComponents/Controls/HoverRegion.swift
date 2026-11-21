package import AppKit
package import SwiftUI

/// The area a Settings view hears the pointer in: an AppKit view over it with one tracking area (enters, exits and
/// moves over its visible bounds), telling only changes of whether the point the last event carried lies in its bounds.
/// It takes no click and is no element for assistive tools, so the view under it keeps both.
package struct ControlHoverRegion: NSViewRepresentable {
    /// Whether the view under the region takes a click: a disabled one is never hovered.
    let enabled: Bool
    /// Hears whether the pointer is over the enabled view, and which region says so.
    let changed: (Bool, AnyObject) -> Void

    /// Wraps the tracking area above an existing control.
    package init(enabled: Bool, changed: @escaping (Bool, AnyObject) -> Void) {
        self.enabled = enabled
        self.changed = changed
    }

    /// The region's view, hearing the pointer for the view under it.
    package func makeNSView(context: Context) -> ControlHoverView {
        let view = ControlHoverView()
        view.changed = changed
        view.enabled = enabled
        return view
    }

    /// The view under the region changed: the region tells the new listener and enabled state.
    package func updateNSView(_ view: ControlHoverView, context: Context) {
        view.changed = changed
        view.enabled = enabled
    }
}

/// The passive AppKit tracking overlay for a native or hosted control.
package final class ControlHoverView: NSView {
    /// Hears whether the pointer is over the enabled view, and this region.
    package var changed: (Bool, AnyObject) -> Void = { _, _ in }
    /// Whether the view under the region takes a click; turning it off drops the hover.
    package var enabled = true {
        didSet {
            if !enabled {
                set(false)
            }
        }
    }
    /// Whether the pointer is over the enabled view now, as last told.
    package private(set) var inside = false
    /// The tracking area installed.
    private var tracking: NSTrackingArea?

    /// A region that takes no click and is no assistive element.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Clicks go to the view under the region.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// One area over the visible bounds, with enters, exits and moves while the app is active.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came into the region's area: inside where the event's point lies in the bounds.
    override package func mouseEntered(with event: NSEvent) {
        follow(event)
    }

    /// The pointer moved in the area: inside where the event's point lies in the bounds.
    override package func mouseMoved(with event: NSEvent) {
        follow(event)
    }

    /// The pointer left the area.
    override package func mouseExited(with event: NSEvent) {
        set(false)
    }

    /// A region taken out of its window has no pointer over it.
    override package func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil {
            set(false)
        }
    }

    /// Inside where the point `event` carries lies in the bounds and the view is enabled.
    private func follow(_ event: NSEvent) {
        follow(at: convert(event.locationInWindow, from: nil))
    }

    /// Evaluates a local position without installing a real pointer monitor.
    package func follow(at point: CGPoint) {
        set(enabled && bounds.contains(point))
    }

    /// Tells a change.
    private func set(_ now: Bool) {
        guard now != inside else {
            return
        }
        inside = now
        changed(now, self)
    }
}
