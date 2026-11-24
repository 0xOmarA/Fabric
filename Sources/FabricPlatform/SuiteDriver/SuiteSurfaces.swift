package import AppKit
internal import QuartzCore

/// A view whose drawn state the in-app driver reads at every tick of a recording (`rows-record start surfaces`): a rail
/// tile and whether it draws itself chosen, the list pane's background and its palette, the list's header and the view
/// it names. A real-app row reads from it that switching what the rail shows changes all of them in one frame and that
/// nothing moves after it (DECISIONS.md, Motion).
@MainActor
package protocol SuiteDrawnSurface: NSView {
    /// What the view is ("tile", "wash", "list").
    var suiteSurfaceKind: String { get }
    /// What it draws now, in words a row compares ("Home chosen", "workspace", "header Direct messages").
    var suiteSurfaceState: String { get }
}

/// The driver's read of drawn surfaces (`SuiteDrawnSurface`) in the windows: one JSON object for each shown surface, with
/// its kind, its state and the keys of the animations running on its layers or on any layer above it in its window.
@MainActor
package enum SuiteSurfaces {
    /// The surfaces `windows` show now, as JSON objects.
    static func surfaces(in windows: [NSWindow]) -> [[String: Any]] {
        windows.flatMap { window in
            window.contentView.map { surfaces(under: $0, above: []) } ?? []
        }
    }

    /// The shown surfaces at and under `view`, whose ancestors' layers run the animations `above`.
    private static func surfaces(under view: NSView, above: [String]) -> [[String: Any]] {
        guard !view.isHidden else {
            return []
        }
        let moving = above + (view.layer?.animationKeys() ?? [])
        var found: [[String: Any]] = []
        if let surface = view as? any SuiteDrawnSurface {
            let own = view.layer.map { animations(under: $0) } ?? []
            found.append(["kind": surface.suiteSurfaceKind, "state": surface.suiteSurfaceState, "moving": above + own])
        }
        return found + view.subviews.flatMap { surfaces(under: $0, above: moving) }
    }

    /// The animation keys on `layer` and every layer under it.
    private static func animations(under layer: CALayer) -> [String] {
        (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap { animations(under: $0) }
    }
}
