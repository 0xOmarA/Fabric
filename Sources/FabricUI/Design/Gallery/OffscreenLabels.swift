package import AppKit

/// Gets AppKit's label text ready for `cacheDisplay(in:to:)` (DESIGN.md 5.4, "AppKit labels draw their text twice").
///
/// A plain `NSTextField` label (not a subclass) draws its text through a private fast-path subview,
/// `NSTextFieldSimpleLabel`. Under `cacheDisplay(in:to:)` a text field's subviews land in the bitmap twice, so a
/// translucent colour role composites twice: `secondaryLabelColor` reads about #D2D2D2 instead of #9A9A9A on the dark
/// window and #404040 instead of #808080 in light, and `labelColor` becomes near-opaque. A field without the fast path
/// (a subclass of `NSTextField`, or a plain one whose fast-path subview is gone) draws its text through its cell, once,
/// with the same 2 pt padding and line breaking; so do an `NSTextView`, a string drawn in `draw(_:)` and SwiftUI text
/// (W14.1's probes, 2026-10-23). Renders therefore take the fast-path subviews out just before caching. Only renders
/// call this; live windows keep the fast path.
///
/// ```swift
/// OffscreenLabels.prepareForCaching(sheetView)
/// sheetView.cacheDisplay(in: sheetView.bounds, to: rep)
/// ```
@MainActor
package enum OffscreenLabels {
    /// The fast-path class's name. It is a private Swift class of AppKit, so its runtime name is mangled and
    /// `NSClassFromString` does not find it; its name ends in this.
    private static let fastPathName = "NSTextFieldSimpleLabel"

    /// Takes the fast-path subview out of every text field under `root` (and `root` itself), returning how many were
    /// taken out, so the fields draw their text once through their cells. On a macOS without the fast path nothing
    /// matches and nothing changes.
    @discardableResult
    package static func prepareForCaching(_ root: NSView) -> Int {
        var removed = 0
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if view is NSTextField {
                for subview in view.subviews where NSStringFromClass(type(of: subview)).hasSuffix(fastPathName) {
                    subview.removeFromSuperview()
                    removed += 1
                }
            }
            pending.append(contentsOf: view.subviews)
        }
        return removed
    }
}
