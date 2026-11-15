import AppKit
import Testing

@testable import FabricUI

/// A left click on a window of Fabric while another app is active, decided as AppKit's `-[NSWindow sendEvent:]` decides
/// a left mouse-down in a window that is not key: the window's own hit test (from the content view, at the point in
/// window coordinates) finds a view, and that view gets the mouse-down only if it answers `acceptsFirstMouse(for:)` with
/// true for that very event; otherwise the click only brings the window forward. The second click lands in a window that
/// is key by then, so the view gets it whatever it answers.
///
/// The mouse-down is a real `NSEvent` of the window, built here and asked of the view as AppKit asks it. It is not handed
/// to `NSWindow.sendEvent(_:)`: for a window that is not key that activates the app and orders the window front on the
/// owner's screen, and a button that takes it starts AppKit's tracking loop, which never returns in a test. A delivered
/// click reaches a control as its mouse-up inside it does (`performClick`, which sends its action without the loop) and
/// any other view as a mouse-down and a mouse-up at the point. The real-app row A16 proves the same with real clicks
/// posted from another app.
@MainActor
enum InactiveWindowClick {
    /// What a click reached.
    struct Reach: CustomStringConvertible {
        /// The control the click was meant for.
        let name: String
        /// The view the window's hit test found under the click.
        let hit: NSView?
        /// Whether the hit view is the control (or lies inside it).
        let hitIsTheControl: Bool
        /// Whether the hit view got the mouse-down.
        let delivered: Bool

        var description: String {
            "\(name): hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing")\(hitIsTheControl ? " (the control)" : " (not the control)"), \(delivered ? "delivered" : "only brought the window forward")"
        }

        /// The click met the control, and the control refused it.
        var refused: Bool {
            hitIsTheControl && !delivered
        }

        /// The click met the control, and the control acted.
        var acted: Bool {
            hitIsTheControl && delivered
        }
    }

    /// The middle of `view`, in its window's coordinates.
    static func middle(of view: NSView) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// A real left mouse-down at `point` (window coordinates) of `window`.
    static func mouseDown(at point: CGPoint, in window: NSWindow?, type: NSEvent.EventType = .leftMouseDown) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
    }

    /// The first click on `control` (at `point`, its middle by default) while its window is not key: delivered only if the
    /// view the window hits there takes the first mouse.
    @discardableResult
    static func first(_ name: String, on control: NSView, at point: CGPoint? = nil) -> Reach {
        click(name, on: control, at: point, windowIsKey: false)
    }

    /// The second click: the window came forward with the first, so the view the window hits gets it.
    @discardableResult
    static func second(_ name: String, on control: NSView, at point: CGPoint? = nil) -> Reach {
        click(name, on: control, at: point, windowIsKey: true)
    }

    /// What a first click on `control` would reach, without delivering it: for a control whose act opens a menu, which a
    /// test never pops up.
    static func wouldTake(_ name: String, on control: NSView, at point: CGPoint? = nil) -> Reach {
        click(name, on: control, at: point, windowIsKey: false, deliver: false)
    }

    /// A click on `control` at `point`, in a window that is key or not, delivered when `deliver`.
    private static func click(_ name: String, on control: NSView, at point: CGPoint?, windowIsKey: Bool, deliver: Bool = true) -> Reach {
        let window = FormKit.window(of: control)
        let point = point ?? middle(of: control)
        guard let window, !window.isKeyWindow, case .view(let hit) = control.windowHit(at: point), let down = mouseDown(at: point, in: window) else {
            return Reach(name: name, hit: nil, hitIsTheControl: false, delivered: false)
        }
        let delivered = windowIsKey || hit.acceptsFirstMouse(for: down)
        if delivered, deliver {
            if let button = hit as? NSControl {
                button.performClick(nil)
            } else {
                hit.mouseDown(with: down)
                if let up = mouseDown(at: point, in: window, type: .leftMouseUp) {
                    hit.mouseUp(with: up)
                }
            }
        }
        return Reach(name: name, hit: hit, hitIsTheControl: hit === control || hit.isDescendant(of: control), delivered: delivered)
    }

    /// Every view of type `T` under `root`, in drawing order.
    static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else {
            return []
        }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// A titled window, never shown and so never key, holding `controller`'s view laid out.
    static func window(_ controller: NSViewController) -> NSWindow {
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        lay(controller)
        return window
    }

    /// Runs `controller`'s constraint and layout pass, where a form draws its model's state.
    static func lay(_ controller: NSViewController) {
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
    }
}
