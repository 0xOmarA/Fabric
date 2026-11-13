package import AppKit

/// Where the window's own hit test lands at a point: what a click there would reach.
package enum WindowHit {
    /// The view is in no window, so nothing can lie over it.
    case outsideWindow
    /// The window hits nothing there.
    case nothing
    /// The deepest view the window hits there.
    case view(NSView)
}

/// What a click at a point would reach, for the views that show a hover.
extension NSView {
    /// What a click at `point` (window coordinates) would reach in this view's window, by the window's hit test.
    package func windowHit(at point: CGPoint) -> WindowHit {
        guard let window = FormKit.window(of: self), let content = window.contentView else {
            return .outsideWindow
        }
        // `hitTest` takes the point in the content view's superview, the window's frame view, whose origin is the window's.
        let local = content.convert(point, from: nil)
        guard let hit = content.hitTest(CGPoint(x: local.x + content.frame.minX, y: local.y + content.frame.minY)) else {
            return .nothing
        }
        return .view(hit)
    }

    /// Whether a click at `point` (window coordinates) would reach this view or a view inside it. This is the rule for
    /// hover: a view shows its hover only where a click would reach it, never under something that lies over it and
    /// takes the click (a modal's scrim, a floating bar, a card, a pill), which a tracking area alone cannot tell, as it
    /// fires from geometry whatever covers it. Outside a window nothing covers the view, so it is reached wherever the
    /// point is in its bounds.
    package func receivesClick(at point: CGPoint) -> Bool {
        switch windowHit(at: point) {
        case .outsideWindow: bounds.contains(convert(point, from: nil))
        case .nothing: false
        case .view(let hit): hit.isDescendant(of: self)
        }
    }
}
