package import AppKit

/// Gets the label roles on glass ready for `cacheDisplay(in:to:)` (DESIGN.md 5.4, "No vibrancy on glass").
///
/// On screen, text and glyphs on glass in `labelColor` are vibrant and draw pure white in dark [M 09: the chip's name
/// #FFFFFF] (2.9). Offscreen there is no vibrancy, so they draw at the role's alpha (#DCDCDC for a symbol over the
/// dark fallback). Renders therefore draw label roles on glass at full opacity: just before caching, every button
/// tint, image tint and text colour inside an `NSGlassEffectView` that is `labelColor` becomes that colour, resolved
/// in the view's appearance, with its alpha at 1. Only renders call this; live windows keep the role and let the glass
/// make it vibrant.
///
/// ```swift
/// OffscreenGlass.prepareForCaching(sheetView)
/// sheetView.cacheDisplay(in: sheetView.bounds, to: rep)
/// ```
@MainActor
package enum OffscreenGlass {
    /// Brings every `labelColor` tint and text colour on glass under `root` to full opacity, returning how many it
    /// changed. Other roles keep their colour: only the label role is vibrant white on glass.
    @discardableResult
    package static func prepareForCaching(_ root: NSView) -> Int {
        var changed = 0
        var pending: [(view: NSView, onGlass: Bool)] = [(root, false)]
        while let item = pending.popLast() {
            let onGlass = item.onGlass || item.view is NSGlassEffectView
            if onGlass {
                changed += opaque(item.view)
            }
            pending.append(contentsOf: item.view.subviews.map { (view: $0, onGlass: onGlass) })
        }
        return changed
    }

    /// Replaces `view`'s own `labelColor` tint or text colour with the opaque one, returning how many it replaced.
    private static func opaque(_ view: NSView) -> Int {
        let label = FabricColor.color(.glassLabel)
        let full = opaqueLabel(in: view.effectiveAppearance)
        switch view {
        case let button as NSButton where button.contentTintColor == label:
            button.contentTintColor = full
            return 1
        case let image as NSImageView where image.contentTintColor == label:
            image.contentTintColor = full
            return 1
        case let field as NSTextField where field.textColor == label:
            field.textColor = full
            return 1
        default:
            return 0
        }
    }

    /// `labelColor` as `appearance` draws it, at full opacity.
    private static func opaqueLabel(in appearance: NSAppearance) -> NSColor {
        let value = FabricColor.resolved(.glassLabel, in: DesignAppearance(appearance))
        return SRGBValue(red: value.red, green: value.green, blue: value.blue).color
    }
}
